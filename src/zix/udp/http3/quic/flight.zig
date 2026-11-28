//! ZIX Http3 quic flight
//!
//! ### file: src/zix/udp/http3/quic/flight.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Builds the server Handshake flight (RFC 9001 4, RFC 8446 4.3):
//! EncryptedExtensions with ALPN h3 and the transport parameters, then Certificate,
//! CertificateVerify, and Finished from tlz, sealed into a Handshake packet.
//!
//! ### note:
//!
//! n/a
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
const tlz = @import("tlz");
const protection = @import("protection.zig");
const varint = @import("varint.zig");
const crypto = @import("crypto.zig");
const AesKeys = @import("AesKeys.zig");

// --------------------------------------------------------- //
// Private:

const certificate = tlz.certificate;

/// Room `buildCertificate` adds around the DER: type, three u24 lengths, the empty
/// request context, and the empty entry extensions.
const CERTIFICATE_OVERHEAD: usize = 1 + 3 + 1 + 3 + 3 + 2;

/// Append one integer transport parameter (RFC 9000 18.1).
fn putIntParam(buf: []u8, pos: *usize, id: u64, value: u64) void {
    pos.* += varint.write(buf[pos.*..], id);
    pos.* += varint.write(buf[pos.*..], varint.encodedLen(value));
    pos.* += varint.write(buf[pos.*..], value);
}

/// Append one byte string transport parameter (RFC 9000 18.1).
fn putBytesParam(buf: []u8, pos: *usize, id: u64, value: []const u8) void {
    pos.* += varint.write(buf[pos.*..], id);
    pos.* += varint.write(buf[pos.*..], value.len);
    @memcpy(buf[pos.*..][0..value.len], value);
    pos.* += value.len;
}

/// Encode the server transport parameters (RFC 9000 18.2). The peer checks the two
/// connection ID parameters, so they carry the first client DCID and our SCID.
fn encodeTransportParams(
    buf: []u8,
    original_dcid: []const u8,
    source_cid: []const u8,
    max_idle_ms: u64,
    max_streams: u64,
) usize {
    var pos: usize = 0;

    putBytesParam(buf, &pos, 0x00, original_dcid);
    putBytesParam(buf, &pos, 0x0f, source_cid);
    putIntParam(buf, &pos, 0x01, max_idle_ms);
    putIntParam(buf, &pos, 0x04, INITIAL_MAX_DATA);
    putIntParam(buf, &pos, 0x05, INITIAL_MAX_STREAM_DATA);
    putIntParam(buf, &pos, 0x06, INITIAL_MAX_STREAM_DATA);
    putIntParam(buf, &pos, 0x07, INITIAL_MAX_STREAM_DATA);
    putIntParam(buf, &pos, 0x08, max_streams);
    putIntParam(buf, &pos, 0x09, max_streams);

    return pos;
}

/// Append one handshake message to the flight and the transcript.
fn appendMessage(
    flight: []u8,
    len: *usize,
    transcript: *tlz.key_schedule.Transcript,
    message: []const u8,
) void {
    @memcpy(flight[len.*..][0..message.len], message);
    len.* += message.len;
    transcript.update(message);
}

// --------------------------------------------------------- //
// Public:

/// The connection byte budget sent as initial_max_data (RFC 9000 18.2), also the
/// window replenishMaxData keeps ahead of the client.
pub const INITIAL_MAX_DATA: u64 = 1048576;

/// The per stream byte budget sent as initial_max_stream_data_* (RFC 9000 18.2),
/// also the window a held request stream is extended by.
pub const INITIAL_MAX_STREAM_DATA: u64 = 262144;

/// Build EncryptedExtensions (RFC 8446 4.3.1) with ALPN "h3" and the
/// quic_transport_parameters extension (RFC 9001 8.2).
///
/// Note:
/// - `buf` must hold the message, 512 bytes cover two 20-byte CIDs.
///
/// Param:
/// buf - []u8 (the destination)
/// original_dcid - []const u8 (the first client Initial DCID)
/// source_cid - []const u8 (our SCID)
/// max_idle_ms - u64 (max_idle_timeout)
/// max_streams - u64 (initial_max_streams_bidi and _uni)
///
/// Return:
/// - []const u8 (the message, a view into `buf`)
pub fn buildEncryptedExtensions(
    buf: []u8,
    original_dcid: []const u8,
    source_cid: []const u8,
    max_idle_ms: u64,
    max_streams: u64,
) []const u8 {
    var pos: usize = 0;
    buf[pos] = 0x08;
    pos += 1;
    const msg_len_at = pos;
    pos += 3;
    const exts_len_at = pos;
    pos += 2;
    const exts_start = pos;

    std.mem.writeInt(u16, buf[pos..][0..2], 0x0010, .big);
    pos += 2;
    const alpn_len_at = pos;
    pos += 2;
    const alpn_start = pos;
    std.mem.writeInt(u16, buf[pos..][0..2], 3, .big);
    pos += 2;
    buf[pos] = 2;
    pos += 1;
    @memcpy(buf[pos..][0..2], "h3");
    pos += 2;
    std.mem.writeInt(u16, buf[alpn_len_at..][0..2], @intCast(pos - alpn_start), .big);

    std.mem.writeInt(u16, buf[pos..][0..2], 0x0039, .big);
    pos += 2;
    const tp_len_at = pos;
    pos += 2;
    const tp_start = pos;
    const params = buf[pos..];
    pos += encodeTransportParams(params, original_dcid, source_cid, max_idle_ms, max_streams);
    std.mem.writeInt(u16, buf[tp_len_at..][0..2], @intCast(pos - tp_start), .big);

    std.mem.writeInt(u16, buf[exts_len_at..][0..2], @intCast(pos - exts_start), .big);

    const msg_len = pos - (msg_len_at + 3);
    buf[msg_len_at] = @truncate(msg_len >> 16);
    buf[msg_len_at + 1] = @truncate(msg_len >> 8);
    buf[msg_len_at + 2] = @truncate(msg_len);

    return buf[0..pos];
}

/// Build the server Handshake flight and seal it into one Handshake packet
/// (RFC 9001 4): EncryptedExtensions, Certificate, CertificateVerify, Finished.
///
/// Note:
/// - Each message is fed to `transcript`, it ends through the server Finished.
/// - The whole flight rides one packet, a certificate DER past 2035 bytes is null.
/// - The RSA PSS salt is all zero, as in the old tree. ECDSA and Ed25519 ignore it.
///
/// Param:
/// out - []u8 (receives the sealed packet)
/// server_keys - AesKeys (the server Handshake keys)
/// server_traffic - crypto.Secret (the server handshake traffic secret)
/// dcid - []const u8 (the client's SCID, our reply DCID)
/// scid - []const u8 (our SCID)
/// transcript - *tlz.key_schedule.Transcript (through ClientHello and ServerHello)
/// cert_der - []const u8 (the server certificate DER)
/// signing_key - tlz.SigningKey (the certificate key)
/// original_dcid - []const u8 (the first client Initial DCID)
/// source_cid - []const u8 (our SCID, for the transport parameter)
/// max_idle_ms - u64 (max_idle_timeout)
/// max_streams - u64 (the stream limits)
///
/// Return:
/// - ?[]const u8 (the sealed packet, null on a size or signing failure)
pub fn buildHandshakeFlight(
    out: []u8,
    server_keys: AesKeys,
    server_traffic: crypto.Secret,
    dcid: []const u8,
    scid: []const u8,
    transcript: *tlz.key_schedule.Transcript,
    cert_der: []const u8,
    signing_key: tlz.SigningKey,
    original_dcid: []const u8,
    source_cid: []const u8,
    max_idle_ms: u64,
    max_streams: u64,
) ?[]const u8 {
    var cert_buf: [2048]u8 = undefined;
    if (cert_der.len > cert_buf.len - CERTIFICATE_OVERHEAD) return null;

    var flight: [4096]u8 = undefined;
    var len: usize = 0;

    var ee_buf: [512]u8 = undefined;
    const ee =
        buildEncryptedExtensions(&ee_buf, original_dcid, source_cid, max_idle_ms, max_streams);
    appendMessage(&flight, &len, transcript, ee);

    appendMessage(&flight, &len, transcript, certificate.buildCertificate(&cert_buf, cert_der));

    var cv_buf: [600]u8 = undefined;
    const pss_salt: [tlz.key_schedule.HASH_LENGTH]u8 = @splat(0);
    const hash = transcript.current();
    const signed = certificate.buildCertificateVerify(&cv_buf, signing_key, hash, pss_salt);
    const cert_verify = signed catch |err| switch (err) {
        error.Tlz_Certificate_SignFailed,
        error.Tlz_Certificate_InvalidKey,
        error.Tlz_Certificate_MessageTooLong,
        => return null,
    };
    appendMessage(&flight, &len, transcript, cert_verify);

    var fin_buf: [128]u8 = undefined;
    const finished_key = certificate.finishedKey(server_traffic);
    const finished = certificate.buildFinished(&fin_buf, finished_key, transcript.current());
    appendMessage(&flight, &len, transcript, finished);

    var frame_buf: [4200]u8 = undefined;
    var pos: usize = 0;
    frame_buf[pos] = 0x06;
    pos += 1;
    pos += varint.write(frame_buf[pos..], 0);
    pos += varint.write(frame_buf[pos..], len);
    @memcpy(frame_buf[pos..][0..len], flight[0..len]);
    pos += len;

    const frames = frame_buf[0..pos];
    const sealed = protection.sealHandshake(out, server_keys, dcid, scid, 0, frames);

    return sealed catch |err| switch (err) {
        error.ZixHttp3_Protection_Truncated,
        error.ZixHttp3_Protection_WrongHeaderForm,
        error.ZixHttp3_Protection_FixedBitZero,
        error.ZixHttp3_Protection_ConnectionIdTooLong,
        error.ZixHttp3_Protection_NotInitial,
        error.ZixHttp3_Protection_NotHandshake,
        error.ZixHttp3_Protection_NotShort,
        error.ZixHttp3_Protection_HeaderTooLong,
        error.ZixHttp3_Protection_Decrypt,
        => null,
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const frame = @import("frame.zig");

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

fn testSigningKey() !tlz.SigningKey {
    const Ed25519 = std.crypto.sign.Ed25519;

    return .{
        .ed25519 = try Ed25519.KeyPair.generateDeterministic(@splat(0x42)),
    };
}

fn testFlight(
    out: []u8,
    transcript: *tlz.key_schedule.Transcript,
    cert_der: []const u8,
) !?[]const u8 {
    return buildHandshakeFlight(
        out,
        AesKeys.fromSecret(@splat(0x01)),
        @splat(0x02),
        "client01",
        "server01",
        transcript,
        cert_der,
        try testSigningKey(),
        "origdcid",
        "server01",
        30000,
        128,
    );
}

/// The handshake message types of a flight, in order.
fn testMessageTypes(flight: []const u8, types: []u8) usize {
    var pos: usize = 0;
    var count: usize = 0;
    while (pos + 4 <= flight.len and count < types.len) {
        types[count] = flight[pos];
        count += 1;
        const body = (@as(usize, flight[pos + 1]) << 16) |
            (@as(usize, flight[pos + 2]) << 8) |
            flight[pos + 3];
        pos += 4 + body;
    }

    return count;
}

test "zix http3 quic: flight, transport parameters carry the checked connection IDs" {
    var buf: [256]u8 = undefined;
    const dcid = testHex("8394c8f03e515708");
    const scid = testHex("c0ffee00");
    const params = buf[0..encodeTransportParams(&buf, &dcid, &scid, 30000, 128)];

    try std.testing.expectEqualSlices(u8, &[_]u8{ 0x00, 8 }, params[0..2]);
    try std.testing.expectEqualSlices(u8, &dcid, params[2..10]);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 0x0f, 4 }, params[10..12]);
    try std.testing.expectEqualSlices(u8, &scid, params[12..16]);
}

test "zix http3 quic: flight, EncryptedExtensions length matches its body" {
    var buf: [512]u8 = undefined;
    const ee = buildEncryptedExtensions(&buf, "origdcid", "server01", 30000, 128);
    const declared = (@as(usize, ee[1]) << 16) | (@as(usize, ee[2]) << 8) | ee[3];

    try std.testing.expectEqual(@as(u8, 0x08), ee[0]);
    try std.testing.expectEqual(ee.len - 4, declared);
}

test "zix http3 quic: flight, EncryptedExtensions carries ALPN h3 and the parameters" {
    var buf: [512]u8 = undefined;
    const ee = buildEncryptedExtensions(&buf, "origdcid", "server01", 30000, 128);

    try std.testing.expect(std.mem.indexOf(u8, ee, &[_]u8{ 0x02, 'h', '3' }) != null);
    try std.testing.expect(std.mem.indexOf(u8, ee, &[_]u8{ 0x00, 0x39 }) != null);
}

test "zix http3 quic: flight, the packet opens to the four messages in order" {
    var out: [1500]u8 = undefined;
    var transcript = tlz.key_schedule.Transcript.init();
    const sealed = (try testFlight(&out, &transcript, "fake-der")).?;

    var plain: [1500]u8 = undefined;
    const keys = AesKeys.fromSecret(@splat(0x01));
    const opened = try protection.openHandshake(sealed, keys, &plain);
    const parsed = try frame.parseFrame(opened.payload);

    var types: [8]u8 = undefined;
    const count = testMessageTypes(parsed.frame.crypto.data, &types);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 0x08, 0x0b, 0x0f, 0x14 }, types[0..count]);
}

test "zix http3 quic: flight, the transcript ends through the server Finished" {
    var out: [1500]u8 = undefined;
    var transcript = tlz.key_schedule.Transcript.init();
    const sealed = (try testFlight(&out, &transcript, "fake-der")).?;

    var plain: [1500]u8 = undefined;
    const keys = AesKeys.fromSecret(@splat(0x01));
    const opened = try protection.openHandshake(sealed, keys, &plain);
    const parsed = try frame.parseFrame(opened.payload);

    var replay = tlz.key_schedule.Transcript.init();
    replay.update(parsed.frame.crypto.data);
    try std.testing.expectEqualSlices(u8, &replay.current(), &transcript.current());
}

test "zix http3 quic: flight, a certificate past the buffer is null" {
    var out: [1500]u8 = undefined;
    var transcript = tlz.key_schedule.Transcript.init();
    const big: [2048]u8 = @splat(0x30);

    try std.testing.expect((try testFlight(&out, &transcript, &big)) == null);
}

test "zix http3 quic: flight, a certificate at the buffer limit is built" {
    var out: [4500]u8 = undefined;
    var transcript = tlz.key_schedule.Transcript.init();
    const limit: [2048 - CERTIFICATE_OVERHEAD]u8 = @splat(0x30);

    try std.testing.expect((try testFlight(&out, &transcript, &limit)) != null);
}

test "zix http3 quic: flight, a small output buffer is null" {
    var out: [64]u8 = undefined;
    var transcript = tlz.key_schedule.Transcript.init();

    try std.testing.expect((try testFlight(&out, &transcript, "fake-der")) == null);
}

