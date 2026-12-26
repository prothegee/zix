//! ZIX Http3 quic packet
//!
//! ### file: src/zix/udp/http3/quic/packet.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! QUIC packet numbers and header parsing (RFC 9000 17): the packet number length
//! and decode, and the long and short header split.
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
const varint = @import("varint.zig");

// --------------------------------------------------------- //
// Private:

/// The largest connection ID a version-1 packet may carry (RFC 9000 17.2).
const MAX_CID_LEN: usize = 20;

/// Read one variable-length field and advance the cursor.
fn readField(data: []const u8, pos: *usize) Error!u64 {
    const field = varint.read(data[pos.*..]) catch |err| switch (err) {
        error.ZixHttp3_Varint_Truncated => return Error.ZixHttp3_Packet_Truncated,
    };
    pos.* += field.len;

    return field.value;
}

/// Where a long header packet ends: behind the Token of an Initial and the bytes
/// its Length field counts (RFC 9000 17.2).
fn longPacketEnd(data: []const u8) Error!usize {
    const header = try parseLongHeader(data);
    // Version Negotiation, Retry, and an unknown version carry no Length.
    if (header.version != 1 or header.packet_type == 3) return data.len;

    var pos = data.len - header.rest.len;
    if (header.packet_type == 0) {
        const token_len = try readField(data, &pos);
        if (token_len > data.len - pos) return Error.ZixHttp3_Packet_Truncated;
        pos += @intCast(token_len);
    }

    const length = try readField(data, &pos);
    if (length > data.len - pos) return Error.ZixHttp3_Packet_Truncated;

    return pos + @as(usize, @intCast(length));
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The datagram ends before the header does
    ZixHttp3_Packet_Truncated,
    /// The Header Form bit says this is not the expected header shape
    ZixHttp3_Packet_WrongHeaderForm,
    /// The Fixed Bit is 0: not a valid version-1 packet, it MUST be discarded
    ZixHttp3_Packet_FixedBitZero,
    /// A connection ID length is past the 20-byte version-1 maximum
    ZixHttp3_Packet_ConnectionIdTooLong,
};

/// A long header packet split into its fields.
pub const LongHeader = @import("LongHeader.zig");

/// A short header packet split into its fields.
pub const ShortHeader = @import("ShortHeader.zig");

/// Pick the packet number encoding length (RFC 9000 17.1, Appendix A.2).
///
/// Note:
/// - The size must represent more than twice the unacknowledged range.
/// - `largest_acked` must not be past `full_pn`.
///
/// Param:
/// full_pn - u64 (the packet number to send)
/// largest_acked - ?u64 (the largest number the peer acknowledged, null before any)
///
/// Return:
/// - usize (1 to 4 bytes)
pub fn packetNumberLength(full_pn: u64, largest_acked: ?u64) usize {
    const num_unacked = if (largest_acked) |acked| full_pn - acked else full_pn + 1;

    var bytes: usize = 1;
    while (bytes < 4) : (bytes += 1) {
        const range = @as(u128, 1) << @intCast(8 * bytes);
        if (range > 2 * @as(u128, num_unacked)) break;
    }

    return bytes;
}

/// Recover the full packet number from its truncated wire value (RFC 9000 17.1,
/// Appendix A.3): the candidate closest to the next expected number wins.
///
/// Note:
/// - The window math runs in i128. In u64 `expected - half_window` underflows for
///   the first packets of a connection and shifts packet 1 up to 257.
///
/// Param:
/// largest_pn - u64 (the largest packet number received so far)
/// truncated_pn - u64 (the value read off the wire)
/// pn_nbits - u6 (the wire length in bits, 8 to 32)
///
/// Return:
/// - u64 (the full packet number)
pub fn decodePacketNumber(largest_pn: u64, truncated_pn: u64, pn_nbits: u6) u64 {
    const expected_pn = largest_pn + 1;
    const pn_win: u64 = @as(u64, 1) << pn_nbits;
    const pn_hwin = pn_win / 2;
    const pn_mask = pn_win - 1;

    const candidate_pn = (expected_pn & ~pn_mask) | truncated_pn;

    const candidate: i128 = candidate_pn;
    const expected: i128 = expected_pn;
    const window: i128 = pn_win;
    const half_window: i128 = pn_hwin;
    if (candidate <= expected - half_window and candidate < (@as(i128, 1) << 62) - window) {
        return @intCast(candidate + window);
    }
    if (candidate > expected + half_window and candidate >= window) {
        return @intCast(candidate - window);
    }

    return candidate_pn;
}

/// Parse a version-1 long header (RFC 9000 17.2).
///
/// Param:
/// data - []const u8 (the datagram, from its first byte)
///
/// Return:
/// - LongHeader (views into `data`)
/// - Error.ZixHttp3_Packet_Truncated when the header is cut
/// - Error.ZixHttp3_Packet_WrongHeaderForm when the Header Form bit is 0
/// - Error.ZixHttp3_Packet_FixedBitZero when the Fixed Bit is 0
/// - Error.ZixHttp3_Packet_ConnectionIdTooLong when a CID is past 20 bytes
pub fn parseLongHeader(data: []const u8) Error!LongHeader {
    if (data.len < 6) return Error.ZixHttp3_Packet_Truncated;

    const first = data[0];
    if (first & 0x80 == 0) return Error.ZixHttp3_Packet_WrongHeaderForm;
    if (first & 0x40 == 0) return Error.ZixHttp3_Packet_FixedBitZero;

    const version = std.mem.readInt(u32, data[1..5], .big);

    var pos: usize = 5;
    const dcid_len = data[pos];
    if (dcid_len > MAX_CID_LEN) return Error.ZixHttp3_Packet_ConnectionIdTooLong;
    pos += 1;
    if (data.len < pos + dcid_len) return Error.ZixHttp3_Packet_Truncated;
    const dcid = data[pos .. pos + dcid_len];
    pos += dcid_len;

    if (data.len < pos + 1) return Error.ZixHttp3_Packet_Truncated;
    const scid_len = data[pos];
    if (scid_len > MAX_CID_LEN) return Error.ZixHttp3_Packet_ConnectionIdTooLong;
    pos += 1;
    if (data.len < pos + scid_len) return Error.ZixHttp3_Packet_Truncated;
    const scid = data[pos .. pos + scid_len];
    pos += scid_len;

    return .{
        .packet_type = @intCast((first & 0x30) >> 4),
        .version = version,
        .dcid = dcid,
        .scid = scid,
        .rest = data[pos..],
    };
}

/// The length of the first packet in a datagram. A sender may put several in one
/// (RFC 9000 12.2).
///
/// Note:
/// - A short header packet, and one that does not parse, takes the whole rest.
///
/// Param:
/// data - []const u8 (the datagram, or what is left of it)
///
/// Return:
/// - usize (at least 1 when `data` is not empty)
pub fn firstPacketLen(data: []const u8) usize {
    if (data.len == 0 or data[0] & 0x80 == 0) return data.len;

    return longPacketEnd(data) catch |err| switch (err) {
        // The packet is opened as it is, and refused there.
        else => data.len,
    };
}

/// Parse a version-1 short header (RFC 9000 17.3).
///
/// Note:
/// - The DCID length is not on the wire, the receiver knows the length it issued.
///
/// Param:
/// data - []const u8 (the datagram, from its first byte)
/// dcid_len - usize (the locally issued connection ID length)
///
/// Return:
/// - ShortHeader (views into `data`)
/// - Error.ZixHttp3_Packet_Truncated when the header is cut
/// - Error.ZixHttp3_Packet_WrongHeaderForm when the Header Form bit is 1
/// - Error.ZixHttp3_Packet_FixedBitZero when the Fixed Bit is 0
pub fn parseShortHeader(data: []const u8, dcid_len: usize) Error!ShortHeader {
    if (data.len < 1 + dcid_len) return Error.ZixHttp3_Packet_Truncated;

    const first = data[0];
    if (first & 0x80 != 0) return Error.ZixHttp3_Packet_WrongHeaderForm;
    if (first & 0x40 == 0) return Error.ZixHttp3_Packet_FixedBitZero;

    return .{
        .spin_bit = first & 0x20 != 0,
        .key_phase = first & 0x04 != 0,
        .pn_length = @as(usize, first & 0x03) + 1,
        .dcid = data[1 .. 1 + dcid_len],
        .rest = data[1 + dcid_len ..],
    };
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

test "zix http3 quic: packet, packetNumberLength follows RFC 9000 A.2" {
    try std.testing.expectEqual(@as(usize, 2), packetNumberLength(0xac5c02, 0xabe8b3));
    try std.testing.expectEqual(@as(usize, 3), packetNumberLength(0xace8fe, 0xabe8b3));
}

test "zix http3 quic: packet, packetNumberLength without an ack sizes from zero" {
    try std.testing.expectEqual(@as(usize, 1), packetNumberLength(0, null));
    try std.testing.expectEqual(@as(usize, 2), packetNumberLength(200, null));
}

test "zix http3 quic: packet, decodePacketNumber follows RFC 9000 A.3" {
    const decoded = decodePacketNumber(0xa82f30ea, 0x9b32, 16);

    try std.testing.expectEqual(@as(u64, 0xa82f9b32), decoded);
}

test "zix http3 quic: packet, decodePacketNumber keeps numbers below half a window" {
    try std.testing.expectEqual(@as(u64, 1), decodePacketNumber(0, 1, 8));
    try std.testing.expectEqual(@as(u64, 2), decodePacketNumber(1, 2, 8));
    try std.testing.expectEqual(@as(u64, 0), decodePacketNumber(0, 0, 8));
}

test "zix http3 quic: packet, decodePacketNumber crosses the 1-byte boundary" {
    try std.testing.expectEqual(@as(u64, 256), decodePacketNumber(255, 0x00, 8));
    try std.testing.expectEqual(@as(u64, 301), decodePacketNumber(300, 0x2d, 8));
}

test "zix http3 quic: packet, parseLongHeader splits every field" {
    const long = testHex("c300000001088394c8f03e515708041122334400");
    const header = try parseLongHeader(&long);

    try std.testing.expectEqual(@as(u2, 0), header.packet_type);
    try std.testing.expectEqual(@as(u32, 1), header.version);
    try std.testing.expectEqualSlices(u8, &testHex("8394c8f03e515708"), header.dcid);
    try std.testing.expectEqualSlices(u8, &testHex("11223344"), header.scid);
    try std.testing.expectEqualSlices(u8, &testHex("00"), header.rest);
}

test "zix http3 quic: packet, parseLongHeader with Fixed Bit 0 is FixedBitZero" {
    try std.testing.expectError(
        Error.ZixHttp3_Packet_FixedBitZero,
        parseLongHeader(&testHex("830000000100")),
    );
}

test "zix http3 quic: packet, parseLongHeader with a 21-byte CID is ConnectionIdTooLong" {
    try std.testing.expectError(
        Error.ZixHttp3_Packet_ConnectionIdTooLong,
        parseLongHeader(&testHex("c30000000115")),
    );
}

test "zix http3 quic: packet, parseLongHeader on a short header is WrongHeaderForm" {
    try std.testing.expectError(
        Error.ZixHttp3_Packet_WrongHeaderForm,
        parseLongHeader(&testHex("430000000100")),
    );
}

test "zix http3 quic: packet, parseLongHeader past the DCID is Truncated" {
    try std.testing.expectError(
        Error.ZixHttp3_Packet_Truncated,
        parseLongHeader(&testHex("c3")),
    );
    try std.testing.expectError(
        Error.ZixHttp3_Packet_Truncated,
        parseLongHeader(&testHex("c3000000010883")),
    );
}

test "zix http3 quic: packet, parseShortHeader splits every field" {
    const short = testHex("43cafebabe11223344aabbcc");
    const header = try parseShortHeader(&short, 8);

    try std.testing.expect(!header.spin_bit);
    try std.testing.expect(!header.key_phase);
    try std.testing.expectEqual(@as(usize, 4), header.pn_length);
    try std.testing.expectEqualSlices(u8, &testHex("cafebabe11223344"), header.dcid);
    try std.testing.expectEqualSlices(u8, &testHex("aabbcc"), header.rest);
}

test "zix http3 quic: packet, parseShortHeader with Fixed Bit 0 is FixedBitZero" {
    try std.testing.expectError(
        Error.ZixHttp3_Packet_FixedBitZero,
        parseShortHeader(&testHex("03cafebabe11223344"), 8),
    );
}

test "zix http3 quic: packet, parseShortHeader on a long header is WrongHeaderForm" {
    try std.testing.expectError(
        Error.ZixHttp3_Packet_WrongHeaderForm,
        parseShortHeader(&testHex("c3cafebabe11223344"), 8),
    );
}

test "zix http3 quic: packet, parseShortHeader shorter than the DCID is Truncated" {
    try std.testing.expectError(
        Error.ZixHttp3_Packet_Truncated,
        parseShortHeader(&testHex("43cafe"), 8),
    );
}

test "zix http3 quic: packet, firstPacketLen splits an Initial from the packet behind it" {
    const datagram = testHex("c000000001" ++ "01aa01bb" ++ "00" ++ "02aabb" ++ "40ff");
    const token = "0177";
    const with_token = testHex("c000000001" ++ "01aa01bb" ++ token ++ "02aabb" ++ "40ff");

    try std.testing.expectEqual(datagram.len - 2, firstPacketLen(&datagram));
    try std.testing.expectEqual(with_token.len - 2, firstPacketLen(&with_token));
}

test "zix http3 quic: packet, firstPacketLen of a Handshake packet has no Token" {
    const datagram = testHex("e000000001" ++ "01aa01bb" ++ "02aabb" ++ "40ff");

    try std.testing.expectEqual(datagram.len - 2, firstPacketLen(&datagram));
}

test "zix http3 quic: packet, firstPacketLen of a short header is the rest" {
    try std.testing.expectEqual(@as(usize, 4), firstPacketLen(&testHex("40aabbcc")));
    try std.testing.expectEqual(@as(usize, 0), firstPacketLen(""));
}

test "zix http3 quic: packet, firstPacketLen with a Length past the end is the rest" {
    const datagram = testHex("e000000001" ++ "01aa01bb" ++ "20aabb");

    try std.testing.expectEqual(datagram.len, firstPacketLen(&datagram));
}

test "zix http3 quic: packet, firstPacketLen without a Length is the rest" {
    const retry = testHex("f000000001" ++ "01aa01bb" ++ "00aabb");
    const negotiation = testHex("c000000000" ++ "01aa01bb" ++ "00aabb");

    try std.testing.expectEqual(retry.len, firstPacketLen(&retry));
    try std.testing.expectEqual(negotiation.len, firstPacketLen(&negotiation));
}

