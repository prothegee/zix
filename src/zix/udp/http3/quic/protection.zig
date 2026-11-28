//! ZIX Http3 quic protection
//!
//! ### file: src/zix/udp/http3/quic/protection.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! QUIC packet protection (RFC 9001 5.3, 5.4): open and seal Initial, Handshake,
//! and short header packets, header protection plus AES-128-GCM.
//!
//! ### note:
//!
//! Every open and seal takes one packet. Splitting a datagram into coalesced
//! packets is the caller's job.
//!
//! ---------------------------------------------------------
//!
//! ### licenses:
//!
//! - BSD-3-Clause
//!
//! ### copyright:
//!
//! - (c) Prana Ron // @prothegee // prothegee@pm.me
//!
//! ### contributors:
//!
//! - Prana Ron // @prothegee // prothegee@pm.me
//!

const std = @import("std");
const crypto = @import("crypto.zig");
const packet = @import("packet.zig");
const varint = @import("varint.zig");
const AesKeys = @import("AesKeys.zig");

// --------------------------------------------------------- //
// Private:

const Aes128Gcm = std.crypto.aead.aes_gcm.Aes128Gcm;

const TAG_LEN = Aes128Gcm.tag_length;

/// Parse the long header, translated into this module's set.
fn longHeader(data: []const u8) Error!packet.LongHeader {
    return packet.parseLongHeader(data) catch |err| switch (err) {
        error.ZixHttp3_Packet_Truncated => Error.ZixHttp3_Protection_Truncated,
        error.ZixHttp3_Packet_WrongHeaderForm => Error.ZixHttp3_Protection_WrongHeaderForm,
        error.ZixHttp3_Packet_FixedBitZero => Error.ZixHttp3_Protection_FixedBitZero,
        error.ZixHttp3_Packet_ConnectionIdTooLong => {
            return Error.ZixHttp3_Protection_ConnectionIdTooLong;
        },
    };
}

/// Read one variable-length field, translated into this module's set.
fn readVarint(data: []const u8) Error!varint.Varint {
    return varint.read(data) catch |err| switch (err) {
        error.ZixHttp3_Varint_Truncated => Error.ZixHttp3_Protection_Truncated,
    };
}

/// The packet number offset of an Initial (RFC 9000 17.2.2): after the Token
/// Length, the Token, and the Length field.
fn initialPnOffset(data: []const u8, header: packet.LongHeader) Error!usize {
    var pos = data.len - header.rest.len;

    const token = try readVarint(data[pos..]);
    pos += token.len;
    if (token.value > data.len - pos) return Error.ZixHttp3_Protection_Truncated;
    pos += @intCast(token.value);

    const length = try readVarint(data[pos..]);

    return pos + length.len;
}

/// The packet number offset of a Handshake packet (RFC 9000 17.2.4): after the
/// Length field, no Token.
fn handshakePnOffset(data: []const u8, header: packet.LongHeader) Error!usize {
    const pos = data.len - header.rest.len;
    const length = try readVarint(data[pos..]);

    return pos + length.len;
}

/// The packet number length the send path uses: the fewest bytes of the full value.
fn sealPnLength(packet_number: u32) usize {
    if (packet_number <= 0xff) return 1;
    if (packet_number <= 0xffff) return 2;

    return 4;
}

/// Remove header protection, recover the packet number, and open the AEAD.
///
/// Note:
/// - `first_mask` is 0x0f for a long header and 0x1f for a short one (RFC 9001 5.4.1).
/// - `hdr_buf` holds the unprotected header, the AEAD associated data.
fn openAt(
    data: []const u8,
    keys: AesKeys,
    out: []u8,
    pn_offset: usize,
    first_mask: u8,
    largest_pn: ?u64,
    hdr_buf: []u8,
) Error!Opened {
    const sample_offset = pn_offset + 4;
    if (data.len < sample_offset + 16) return Error.ZixHttp3_Protection_Truncated;

    const mask = crypto.headerMaskAes(keys.hp, data[sample_offset..][0..16].*);
    const first = data[0] ^ (mask[0] & first_mask);
    const pn_len: usize = @as(usize, first & 0x03) + 1;
    const header_len = pn_offset + pn_len;
    if (header_len > hdr_buf.len) return Error.ZixHttp3_Protection_HeaderTooLong;

    @memcpy(hdr_buf[0..header_len], data[0..header_len]);
    hdr_buf[0] = first;

    var truncated_pn: u64 = 0;
    for (0..pn_len) |i| {
        const byte = data[pn_offset + i] ^ mask[1 + i];
        hdr_buf[pn_offset + i] = byte;
        truncated_pn = (truncated_pn << 8) | byte;
    }

    const full_pn = if (largest_pn) |largest|
        packet.decodePacketNumber(largest, truncated_pn, @intCast(pn_len * 8))
    else
        truncated_pn;

    const ciphertext = data[header_len .. data.len - TAG_LEN];
    if (ciphertext.len > out.len) return Error.ZixHttp3_Protection_Truncated;

    const tag: [TAG_LEN]u8 = data[data.len - TAG_LEN ..][0..TAG_LEN].*;
    const nonce = crypto.aeadNonce(keys.iv, full_pn);
    const plain = out[0..ciphertext.len];
    const aad = hdr_buf[0..header_len];
    Aes128Gcm.decrypt(plain, ciphertext, tag, aad, nonce, keys.key) catch |err| switch (err) {
        error.AuthenticationFailed => return Error.ZixHttp3_Protection_Decrypt,
    };

    return .{
        .packet_number = full_pn,
        .payload = plain,
    };
}

/// AEAD-seal the payload behind a written header, then apply header protection.
fn sealAt(
    out: []u8,
    keys: AesKeys,
    header_len: usize,
    pn_offset: usize,
    pn_len: usize,
    first_mask: u8,
    packet_number: u32,
    payload: []const u8,
) Error![]const u8 {
    const packet_len = header_len + payload.len + TAG_LEN;
    if (packet_len < pn_offset + 4 + 16) return Error.ZixHttp3_Protection_Truncated;

    const nonce = crypto.aeadNonce(keys.iv, packet_number);
    const sealed = out[header_len .. header_len + payload.len];
    const tag = out[header_len + payload.len ..][0..TAG_LEN];
    Aes128Gcm.encrypt(sealed, tag, payload, out[0..header_len], nonce, keys.key);

    const mask = crypto.headerMaskAes(keys.hp, out[pn_offset + 4 ..][0..16].*);
    out[0] ^= mask[0] & first_mask;
    for (0..pn_len) |i| out[pn_offset + i] ^= mask[1 + i];

    return out[0..packet_len];
}

/// Write the packet number on `pn_len` bytes, big endian.
fn writePn(out: []u8, packet_number: u32, pn_len: usize) void {
    var pn_bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &pn_bytes, packet_number, .big);
    @memcpy(out[0..pn_len], pn_bytes[4 - pn_len ..]);
}

/// Build and protect a long header packet. `first_base` carries the type bits
/// (0xc0 Initial, 0xe0 Handshake), `with_token` writes the empty Token Length.
fn sealLongHeader(
    out: []u8,
    keys: AesKeys,
    first_base: u8,
    dcid: []const u8,
    scid: []const u8,
    packet_number: u32,
    payload: []const u8,
    with_token: bool,
) Error![]const u8 {
    const pn_len = sealPnLength(packet_number);
    const length_value = pn_len + payload.len + TAG_LEN;
    const header_len =
        1 + 4 + 1 + dcid.len + 1 + scid.len + @intFromBool(with_token) +
        varint.encodedLen(length_value) + pn_len;
    if (header_len + payload.len + TAG_LEN > out.len) return Error.ZixHttp3_Protection_Truncated;

    var pos: usize = 0;
    out[pos] = first_base | @as(u8, @intCast(pn_len - 1));
    pos += 1;
    std.mem.writeInt(u32, out[pos..][0..4], 1, .big);
    pos += 4;
    out[pos] = @intCast(dcid.len);
    pos += 1;
    @memcpy(out[pos..][0..dcid.len], dcid);
    pos += dcid.len;
    out[pos] = @intCast(scid.len);
    pos += 1;
    @memcpy(out[pos..][0..scid.len], scid);
    pos += scid.len;
    if (with_token) pos += varint.write(out[pos..], 0);
    pos += varint.write(out[pos..], length_value);

    const pn_offset = pos;
    writePn(out[pos..], packet_number, pn_len);

    return sealAt(out, keys, header_len, pn_offset, pn_len, 0x0f, packet_number, payload);
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The packet or the output buffer is shorter than header, sample, and tag need
    ZixHttp3_Protection_Truncated,
    /// The Header Form bit does not match the packet kind
    ZixHttp3_Protection_WrongHeaderForm,
    /// The Fixed Bit is 0
    ZixHttp3_Protection_FixedBitZero,
    /// A connection ID length is past the 20-byte version-1 maximum
    ZixHttp3_Protection_ConnectionIdTooLong,
    /// Not a long header Initial packet
    ZixHttp3_Protection_NotInitial,
    /// Not a long header Handshake packet
    ZixHttp3_Protection_NotHandshake,
    /// Not a short header (1-RTT) packet
    ZixHttp3_Protection_NotShort,
    /// The unprotected header does not fit the working buffer
    ZixHttp3_Protection_HeaderTooLong,
    /// AEAD authentication failed: forged, corrupted, or wrong keys
    ZixHttp3_Protection_Decrypt,
};

/// A decrypted packet.
pub const Opened = @import("Opened.zig");

/// The most bytes `sealShort` adds around a payload: the first byte, a 20-byte
/// DCID, a 4-byte packet number, and the tag. An in-place caller reserves it.
pub const SHORT_SEAL_OVERHEAD_MAX: usize = 1 + 20 + 4 + TAG_LEN;

/// Open a long header Initial packet (RFC 9001 5.3, 5.4).
///
/// Note:
/// - `data` is one packet. The recovered number is the wire value, the first
///   Initial has no prior largest.
///
/// Param:
/// data - []const u8 (one Initial packet)
/// keys - AesKeys (the Initial keys of the sender, the client keys on a server)
/// out - []u8 (receives the plaintext, at least the ciphertext length)
///
/// Return:
/// - Opened (packet number plus a view into `out`)
/// - Error.ZixHttp3_Protection_NotInitial when the type is not Initial
/// - Error on a malformed header (translated from packet) or a failed open
pub fn openInitial(data: []const u8, keys: AesKeys, out: []u8) Error!Opened {
    const header = try longHeader(data);
    if (header.packet_type != 0) return Error.ZixHttp3_Protection_NotInitial;

    var hdr_buf: [256]u8 = undefined;
    const pn_offset = try initialPnOffset(data, header);

    return openAt(data, keys, out, pn_offset, 0x0f, null, &hdr_buf);
}

/// Open a long header Handshake packet (RFC 9001 5.3, 5.4).
///
/// Param:
/// data - []const u8 (one Handshake packet)
/// keys - AesKeys (the Handshake keys of the sender)
/// out - []u8 (receives the plaintext, at least the ciphertext length)
///
/// Return:
/// - Opened (packet number plus a view into `out`)
/// - Error.ZixHttp3_Protection_NotHandshake when the type is not Handshake
/// - Error on a malformed header (translated from packet) or a failed open
pub fn openHandshake(data: []const u8, keys: AesKeys, out: []u8) Error!Opened {
    const header = try longHeader(data);
    if (header.packet_type != 2) return Error.ZixHttp3_Protection_NotHandshake;

    var hdr_buf: [256]u8 = undefined;
    const pn_offset = try handshakePnOffset(data, header);

    return openAt(data, keys, out, pn_offset, 0x0f, null, &hdr_buf);
}

/// Open a short header (1-RTT) packet (RFC 9001 5.3, 5.4).
///
/// Note:
/// - A sender truncates the packet number against its largest acked (RFC 9000
///   17.1), so the full number is rebuilt from `largest_pn` (RFC 9000 A.3).
///   Without it every packet past the window fails to decrypt.
///
/// Param:
/// data - []const u8 (one short header packet)
/// keys - AesKeys (the 1-RTT keys of the sender)
/// dcid_len - usize (the locally issued connection ID length)
/// largest_pn - ?u64 (the largest 1-RTT number opened so far, null before any)
/// out - []u8 (receives the plaintext, at least the ciphertext length)
///
/// Return:
/// - Opened (packet number plus a view into `out`)
/// - Error.ZixHttp3_Protection_NotShort when the Header Form bit is 1
/// - Error.ZixHttp3_Protection_Truncated, HeaderTooLong, or Decrypt
pub fn openShort(
    data: []const u8,
    keys: AesKeys,
    dcid_len: usize,
    largest_pn: ?u64,
    out: []u8,
) Error!Opened {
    if (data.len < 1 + dcid_len) return Error.ZixHttp3_Protection_Truncated;
    if (data[0] & 0x80 != 0) return Error.ZixHttp3_Protection_NotShort;

    var hdr_buf: [64]u8 = undefined;

    return openAt(data, keys, out, 1 + dcid_len, 0x1f, largest_pn, &hdr_buf);
}

/// Seal a long header Initial packet with an empty token (RFC 9001 5.3, 5.4).
///
/// Param:
/// out - []u8 (receives the whole packet)
/// keys - AesKeys (the Initial keys of this sender, the server keys on a server)
/// dcid - []const u8 (the peer's SCID, at most 20 bytes)
/// scid - []const u8 (our SCID, at most 20 bytes)
/// packet_number - u32 (the number in the Initial space)
/// payload - []const u8 (the frames, CRYPTO, ACK, PADDING)
///
/// Return:
/// - []const u8 (the protected packet, a view into `out`)
/// - Error.ZixHttp3_Protection_Truncated when `out` is too small or the payload
///   is too short for the header protection sample
pub fn sealInitial(
    out: []u8,
    keys: AesKeys,
    dcid: []const u8,
    scid: []const u8,
    packet_number: u32,
    payload: []const u8,
) Error![]const u8 {
    return sealLongHeader(out, keys, 0xc0, dcid, scid, packet_number, payload, true);
}

/// Seal a long header Handshake packet (RFC 9001 5.3, 5.4): like `sealInitial`,
/// type 2 and no Token field.
///
/// Param:
/// out - []u8 (receives the whole packet)
/// keys - AesKeys (the Handshake keys of this sender)
/// dcid - []const u8 (the peer's SCID, at most 20 bytes)
/// scid - []const u8 (our SCID, at most 20 bytes)
/// packet_number - u32 (the number in the Handshake space)
/// payload - []const u8 (the frames)
///
/// Return:
/// - []const u8 (the protected packet, a view into `out`)
/// - Error.ZixHttp3_Protection_Truncated as in `sealInitial`
pub fn sealHandshake(
    out: []u8,
    keys: AesKeys,
    dcid: []const u8,
    scid: []const u8,
    packet_number: u32,
    payload: []const u8,
) Error![]const u8 {
    return sealLongHeader(out, keys, 0xe0, dcid, scid, packet_number, payload, false);
}

/// Seal a short header (1-RTT) packet (RFC 9001 5.3, 5.4): spin 0, key phase 0.
///
/// Param:
/// out - []u8 (receives the whole packet)
/// keys - AesKeys (the 1-RTT keys of this sender)
/// dcid - []const u8 (the peer's connection ID, written without a length)
/// packet_number - u32 (the number in the 1-RTT space)
/// payload - []const u8 (the frames)
///
/// Return:
/// - []const u8 (the protected packet, a view into `out`)
/// - Error.ZixHttp3_Protection_Truncated as in `sealInitial`
pub fn sealShort(
    out: []u8,
    keys: AesKeys,
    dcid: []const u8,
    packet_number: u32,
    payload: []const u8,
) Error![]const u8 {
    const pn_len = sealPnLength(packet_number);
    const header_len = 1 + dcid.len + pn_len;
    if (header_len + payload.len + TAG_LEN > out.len) return Error.ZixHttp3_Protection_Truncated;

    out[0] = 0x40 | @as(u8, @intCast(pn_len - 1));
    @memcpy(out[1..][0..dcid.len], dcid);
    writePn(out[1 + dcid.len ..], packet_number, pn_len);

    return sealAt(out, keys, header_len, 1 + dcid.len, pn_len, 0x1f, packet_number, payload);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testHex(comptime text: []const u8) [text.len / 2]u8 {
    const bytes = comptime blk: {
        var buf: [text.len / 2]u8 = undefined;
        _ = std.fmt.hexToBytes(&buf, text) catch |err| switch (err) {
            error.InvalidCharacter,
            error.InvalidLength,
            error.NoSpaceLeft,
            => @compileError("malformed test hex"),
        };

        break :blk buf;
    };

    return bytes;
}

fn testKeys() AesKeys {
    const secret: crypto.Secret =
        testHex("9ac312a7f877468ebe69422748ad00a15443f18203a07d6060f688f30f21632b");

    return AesKeys.fromSecret(secret);
}

/// Seal a short header packet with the number forced onto one wire byte while the
/// nonce uses the full number, as a peer does once its largest acked allows it.
fn sealShortTruncated1(out: []u8, keys: AesKeys, dcid: []const u8, full_pn: u64) []const u8 {
    const payload: [40]u8 = @splat(0);
    out[0] = 0x40;
    @memcpy(out[1..][0..dcid.len], dcid);

    const pn_offset = 1 + dcid.len;
    out[pn_offset] = @truncate(full_pn);

    const header_len = pn_offset + 1;
    const nonce = crypto.aeadNonce(keys.iv, full_pn);
    const sealed = out[header_len .. header_len + payload.len];
    const tag = out[header_len + payload.len ..][0..TAG_LEN];
    Aes128Gcm.encrypt(sealed, tag, &payload, out[0..header_len], nonce, keys.key);

    const mask = crypto.headerMaskAes(keys.hp, out[pn_offset + 4 ..][0..16].*);
    out[0] ^= mask[0] & 0x1f;
    out[pn_offset] ^= mask[1];

    return out[0 .. header_len + payload.len + TAG_LEN];
}

test "zix http3 quic: protection, opens the RFC 9001 A.2 client Initial" {
    const secrets = crypto.initialSecrets(&testHex("8394c8f03e515708"));
    const client_keys = AesKeys.fromSecret(secrets.client);
    const header = testHex("c300000001088394c8f03e5157080000449e00000002");
    const crypto_frame = testHex("060040f1010000ed0303ebf8fa56f12939b9584a3896472ec40b");

    var payload: [1162]u8 = @splat(0);
    @memcpy(payload[0..crypto_frame.len], &crypto_frame);

    var protected_packet: [header.len + payload.len + TAG_LEN]u8 = undefined;
    @memcpy(protected_packet[0..header.len], &header);
    const nonce = crypto.aeadNonce(client_keys.iv, 2);
    const sealed = protected_packet[header.len .. header.len + payload.len];
    const tag = protected_packet[header.len + payload.len ..][0..TAG_LEN];
    Aes128Gcm.encrypt(sealed, tag, &payload, &header, nonce, client_keys.key);

    const mask = crypto.headerMaskAes(client_keys.hp, protected_packet[22..][0..16].*);
    protected_packet[0] ^= mask[0] & 0x0f;
    for (0..4) |i| protected_packet[18 + i] ^= mask[1 + i];

    var out: [2048]u8 = undefined;
    const opened = try openInitial(&protected_packet, client_keys, &out);

    try std.testing.expectEqual(@as(u64, 2), opened.packet_number);
    try std.testing.expectEqualSlices(u8, &payload, opened.payload);
}

test "zix http3 quic: protection, sealInitial round trips through openInitial" {
    const secrets = crypto.initialSecrets(&testHex("8394c8f03e515708"));
    const server_keys = AesKeys.fromSecret(secrets.server);

    var payload: [64]u8 = @splat(0);
    const frame_bytes = testHex("0600200200006c0303aabbccddeeff");
    @memcpy(payload[0..frame_bytes.len], &frame_bytes);

    var out: [256]u8 = undefined;
    const dcid = testHex("8394c8f03e515708");
    const sealed = try sealInitial(&out, server_keys, &dcid, &testHex("c0ffee00"), 0, &payload);

    var recovered: [256]u8 = undefined;
    const opened = try openInitial(sealed, server_keys, &recovered);

    try std.testing.expectEqual(@as(u64, 0), opened.packet_number);
    try std.testing.expectEqualSlices(u8, &payload, opened.payload);
}

test "zix http3 quic: protection, sealHandshake round trips through openHandshake" {
    const keys = testKeys();

    var payload: [64]u8 = @splat(0);
    const frame_bytes = testHex("080041020800000eaabbccdd");
    @memcpy(payload[0..frame_bytes.len], &frame_bytes);

    var out: [256]u8 = undefined;
    const dcid = testHex("c0ffee00");
    const sealed = try sealHandshake(&out, keys, &dcid, &testHex("1234"), 300, &payload);

    var recovered: [256]u8 = undefined;
    const opened = try openHandshake(sealed, keys, &recovered);

    try std.testing.expectEqual(@as(u64, 300), opened.packet_number);
    try std.testing.expectEqualSlices(u8, &payload, opened.payload);
}

test "zix http3 quic: protection, sealShort round trips through openShort" {
    const keys = testKeys();
    const dcid = testHex("c0ffee0011223344");

    var payload: [64]u8 = @splat(0);
    const stream_frame = testHex("08000102030405");
    @memcpy(payload[0..stream_frame.len], &stream_frame);

    var out: [256]u8 = undefined;
    const sealed = try sealShort(&out, keys, &dcid, 0, &payload);

    var recovered: [256]u8 = undefined;
    const opened = try openShort(sealed, keys, dcid.len, null, &recovered);

    try std.testing.expectEqual(@as(u64, 0), opened.packet_number);
    try std.testing.expectEqualSlices(u8, &payload, opened.payload);
}

test "zix http3 quic: protection, openShort rebuilds a truncated number past 256" {
    const keys = testKeys();
    const dcid = testHex("c0ffee0011223344");

    var out: [256]u8 = undefined;
    const sealed = sealShortTruncated1(&out, keys, &dcid, 300);

    var recovered: [256]u8 = undefined;
    const opened = try openShort(sealed, keys, dcid.len, 299, &recovered);

    try std.testing.expectEqual(@as(u64, 300), opened.packet_number);
}

test "zix http3 quic: protection, openShort without the largest fails past 256" {
    const keys = testKeys();
    const dcid = testHex("c0ffee0011223344");

    var out: [256]u8 = undefined;
    const sealed = sealShortTruncated1(&out, keys, &dcid, 300);

    var recovered: [256]u8 = undefined;
    try std.testing.expectError(
        Error.ZixHttp3_Protection_Decrypt,
        openShort(sealed, keys, dcid.len, null, &recovered),
    );
}

test "zix http3 quic: protection, openInitial on random ciphertext is Decrypt" {
    const dcid = testHex("8394c8f03e515708");
    const client_keys = AesKeys.fromSecret(crypto.initialSecrets(&dcid).client);

    var tampered: [200]u8 = @splat(0);
    tampered[0] = 0xc3;
    std.mem.writeInt(u32, tampered[1..5], 1, .big);
    tampered[5] = 8;
    @memcpy(tampered[6..14], &dcid);
    _ = varint.write(tampered[16..18], 178);

    var out: [256]u8 = undefined;
    try std.testing.expectError(
        Error.ZixHttp3_Protection_Decrypt,
        openInitial(&tampered, client_keys, &out),
    );
}

test "zix http3 quic: protection, openInitial on a Handshake packet is NotInitial" {
    const keys = testKeys();
    var payload: [32]u8 = @splat(0);
    payload[0] = 0x01;

    var out: [128]u8 = undefined;
    const sealed = try sealHandshake(&out, keys, "abcd", "ef", 0, &payload);

    var recovered: [128]u8 = undefined;
    try std.testing.expectError(
        Error.ZixHttp3_Protection_NotInitial,
        openInitial(sealed, keys, &recovered),
    );
}

test "zix http3 quic: protection, openHandshake on an Initial is NotHandshake" {
    const keys = testKeys();
    var payload: [32]u8 = @splat(0);
    payload[0] = 0x01;

    var out: [128]u8 = undefined;
    const sealed = try sealInitial(&out, keys, "abcd", "ef", 0, &payload);

    var recovered: [128]u8 = undefined;
    try std.testing.expectError(
        Error.ZixHttp3_Protection_NotHandshake,
        openHandshake(sealed, keys, &recovered),
    );
}

test "zix http3 quic: protection, openShort on a long header is NotShort" {
    var recovered: [64]u8 = undefined;
    const long: [48]u8 = @splat(0xc3);

    try std.testing.expectError(
        Error.ZixHttp3_Protection_NotShort,
        openShort(&long, testKeys(), 8, null, &recovered),
    );
}

test "zix http3 quic: protection, a packet shorter than the sample is Truncated" {
    var recovered: [64]u8 = undefined;
    var short: [20]u8 = @splat(0);
    short[0] = 0x40;

    try std.testing.expectError(
        Error.ZixHttp3_Protection_Truncated,
        openShort(&short, testKeys(), 8, null, &recovered),
    );
}

test "zix http3 quic: protection, a token length past the packet is Truncated" {
    var bogus: [64]u8 = @splat(0);
    bogus[0] = 0xc3;
    std.mem.writeInt(u32, bogus[1..5], 1, .big);
    bogus[5] = 0;
    bogus[6] = 0;
    _ = varint.write(bogus[7..15], 1 << 40);

    var recovered: [64]u8 = undefined;
    try std.testing.expectError(
        Error.ZixHttp3_Protection_Truncated,
        openInitial(&bogus, testKeys(), &recovered),
    );
}

test "zix http3 quic: protection, Fixed Bit 0 on an Initial is FixedBitZero" {
    var bogus: [64]u8 = @splat(0);
    bogus[0] = 0x83;
    bogus[4] = 1;

    var recovered: [64]u8 = undefined;
    try std.testing.expectError(
        Error.ZixHttp3_Protection_FixedBitZero,
        openInitial(&bogus, testKeys(), &recovered),
    );
}

test "zix http3 quic: protection, an output buffer below the ciphertext is Truncated" {
    const keys = testKeys();
    const payload: [64]u8 = @splat(0);

    var out: [256]u8 = undefined;
    const sealed = try sealShort(&out, keys, "abcdefgh", 7, &payload);

    var small: [10]u8 = undefined;
    try std.testing.expectError(
        Error.ZixHttp3_Protection_Truncated,
        openShort(sealed, keys, 8, null, &small),
    );
}

test "zix http3 quic: protection, sealing into a small buffer is Truncated" {
    const payload: [64]u8 = @splat(0);
    var out: [20]u8 = undefined;

    try std.testing.expectError(
        Error.ZixHttp3_Protection_Truncated,
        sealInitial(&out, testKeys(), "abcdefgh", "ijkl", 0, &payload),
    );
    try std.testing.expectError(
        Error.ZixHttp3_Protection_Truncated,
        sealShort(&out, testKeys(), "abcdefgh", 0, &payload),
    );
}

test "zix http3 quic: protection, a payload below the sample is Truncated" {
    const payload: [2]u8 = @splat(0);
    var out: [128]u8 = undefined;

    try std.testing.expectError(
        Error.ZixHttp3_Protection_Truncated,
        sealShort(&out, testKeys(), "abcdefgh", 0, &payload),
    );
}

test "zix http3 quic: protection, SHORT_SEAL_OVERHEAD_MAX covers a 20-byte DCID" {
    const payload: [24]u8 = @splat(0);
    var out: [payload.len + SHORT_SEAL_OVERHEAD_MAX]u8 = undefined;
    const dcid: [20]u8 = @splat(7);

    const sealed = try sealShort(&out, testKeys(), &dcid, 0x1_0000, &payload);

    try std.testing.expectEqual(out.len, sealed.len);
}

