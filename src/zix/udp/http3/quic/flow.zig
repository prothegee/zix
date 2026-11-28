//! ZIX Http3 quic flow
//!
//! ### file: src/zix/udp/http3/quic/flow.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! QUIC flow control, ACK, and path validation (RFC 9000 4, 19.3, 19.17, 19.18):
//! the ACK frame parse with its range arithmetic and the PATH_CHALLENGE echo.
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

/// Read one variable-length field and advance the cursor.
fn field(data: []const u8, pos: *usize) Error!u64 {
    const value = varint.read(data[pos.*..]) catch |err| switch (err) {
        error.ZixHttp3_Varint_Truncated => return Error.ZixHttp3_Flow_Truncated,
    };
    pos.* += value.len;

    return value.value;
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The payload ends inside the frame
    ZixHttp3_Flow_Truncated,
    /// A computed packet number went negative: FRAME_ENCODING_ERROR
    ZixHttp3_Flow_FrameEncodingError,
    /// Not a PATH_CHALLENGE or PATH_RESPONSE frame
    ZixHttp3_Flow_WrongType,
};

/// A receiver advertised byte limit.
pub const FlowLimit = @import("FlowLimit.zig");

/// One acknowledged range. The name `Range` follows the old public surface.
pub const Range = @import("AckRange.zig");

/// A parsed ACK frame.
pub const Ack = @import("Ack.zig");

/// Parse an ACK frame from its type byte (RFC 9000 19.3, 19.3.1).
///
/// Note:
/// - smallest = largest - range, next largest = previous smallest - gap - 2.
///   A negative result is FRAME_ENCODING_ERROR.
/// - At most 16 ranges are kept, the largest first. Older ranges past them are
///   still checked and consumed, then dropped: their packets count as unacked.
///
/// Param:
/// data - []const u8 (the payload, from the ACK type byte)
/// ack_delay_exponent - u6 (the peer's transport parameter)
///
/// Return:
/// - Ack (ranges resolved, `consumed` set)
/// - Error.ZixHttp3_Flow_Truncated when the payload ends inside the frame
/// - Error.ZixHttp3_Flow_FrameEncodingError when a packet number goes negative
pub fn parseAck(data: []const u8, ack_delay_exponent: u6) Error!Ack {
    var pos: usize = 0;

    const ack_type = try field(data, &pos);
    const largest = try field(data, &pos);
    const delay = try field(data, &pos);
    const range_count = try field(data, &pos);
    const first_ack_range = try field(data, &pos);

    if (first_ack_range > largest) return Error.ZixHttp3_Flow_FrameEncodingError;

    var ack: Ack = .{
        .largest = largest,
        .delay_us = delay << ack_delay_exponent,
        .ranges = undefined,
        .range_len = 1,
        .ecn = null,
        .consumed = 0,
    };

    var cur_smallest = largest - first_ack_range;
    ack.ranges[0] = .{
        .smallest = cur_smallest,
        .largest = largest,
    };

    var index: u64 = 0;
    while (index < range_count) : (index += 1) {
        const gap = try field(data, &pos);
        const range_len = try field(data, &pos);

        if (cur_smallest < gap + 2) return Error.ZixHttp3_Flow_FrameEncodingError;

        const next_largest = cur_smallest - gap - 2;
        if (range_len > next_largest) return Error.ZixHttp3_Flow_FrameEncodingError;

        const next_smallest = next_largest - range_len;
        if (ack.range_len < ack.ranges.len) {
            ack.ranges[ack.range_len] = .{
                .smallest = next_smallest,
                .largest = next_largest,
            };
            ack.range_len += 1;
        }
        cur_smallest = next_smallest;
    }

    if (ack_type == 0x03) {
        const ect0 = try field(data, &pos);
        const ect1 = try field(data, &pos);
        const ce = try field(data, &pos);
        ack.ecn = .{ ect0, ect1, ce };
    }

    ack.consumed = pos;

    return ack;
}

/// Parse a PATH_CHALLENGE (0x1a) or PATH_RESPONSE (0x1b) frame (RFC 9000 19.17,
/// 19.18).
///
/// Param:
/// data - []const u8 (the payload, from the type byte)
///
/// Return:
/// - [8]u8 (the data field)
/// - Error.ZixHttp3_Flow_Truncated when fewer than 9 bytes are present
/// - Error.ZixHttp3_Flow_WrongType on another frame type
pub fn parsePathData(data: []const u8) Error![8]u8 {
    if (data.len < 9) return Error.ZixHttp3_Flow_Truncated;
    if (data[0] != 0x1a and data[0] != 0x1b) return Error.ZixHttp3_Flow_WrongType;

    return data[1..9].*;
}

/// Whether a PATH_RESPONSE echoes the data of a sent PATH_CHALLENGE (RFC 9000 8.2.3).
///
/// Param:
/// sent_challenge - [8]u8 (the challenge data sent)
/// received_response - [8]u8 (the response data received)
///
/// Return:
/// - bool (true on an exact echo)
pub fn pathValidates(sent_challenge: [8]u8, received_response: [8]u8) bool {
    return std.mem.eql(u8, &sent_challenge, &received_response);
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

fn testManyRanges() [5 + 2 * 20]u8 {
    var frame: [5 + 2 * 20]u8 = @splat(0);
    frame[0] = 0x02;
    frame[1] = 0x3f;
    frame[3] = 20;

    return frame;
}

test "zix http3 quic: flow, parseAck resolves one range" {
    const ack = try parseAck(&testHex("020a000003"), 0);

    try std.testing.expectEqual(@as(u64, 10), ack.largest);
    try std.testing.expectEqual(@as(usize, 1), ack.range_len);
    try std.testing.expectEqual(@as(u64, 7), ack.ranges[0].smallest);
    try std.testing.expectEqual(@as(u64, 10), ack.ranges[0].largest);
    try std.testing.expectEqual(@as(usize, 5), ack.consumed);
}

test "zix http3 quic: flow, parseAck resolves a gap into a second range" {
    const ack = try parseAck(&testHex("020a0001020301"), 0);

    try std.testing.expectEqual(@as(usize, 2), ack.range_len);
    try std.testing.expectEqual(@as(u64, 8), ack.ranges[0].smallest);
    try std.testing.expectEqual(@as(u64, 2), ack.ranges[1].smallest);
    try std.testing.expectEqual(@as(u64, 3), ack.ranges[1].largest);
    try std.testing.expectEqual(@as(usize, 7), ack.consumed);
}

test "zix http3 quic: flow, parseAck reads the ECN counts of type 0x03" {
    const ack = try parseAck(&testHex("030a000003010203"), 0);

    try std.testing.expectEqual([3]u64{ 1, 2, 3 }, ack.ecn.?);
    try std.testing.expectEqual(@as(usize, 8), ack.consumed);
}

test "zix http3 quic: flow, parseAck scales the delay by the exponent" {
    const ack = try parseAck(&testHex("020a40640000"), 3);

    try std.testing.expectEqual(@as(u64, 800), ack.delay_us);
}

test "zix http3 quic: flow, a first range past largest is FrameEncodingError" {
    try std.testing.expectError(
        Error.ZixHttp3_Flow_FrameEncodingError,
        parseAck(&testHex("0202000005"), 0),
    );
}

test "zix http3 quic: flow, a gap below zero is FrameEncodingError" {
    try std.testing.expectError(
        Error.ZixHttp3_Flow_FrameEncodingError,
        parseAck(&testHex("020a0001080100"), 0),
    );
}

test "zix http3 quic: flow, past 16 ranges keeps the 16 largest" {
    const frame = testManyRanges();
    const ack = try parseAck(&frame, 0);

    try std.testing.expectEqual(@as(usize, 16), ack.range_len);
    try std.testing.expectEqual(@as(u64, 63), ack.ranges[0].largest);
    try std.testing.expectEqual(@as(u64, 33), ack.ranges[15].largest);
}

test "zix http3 quic: flow, past 16 ranges still consumes the whole frame" {
    const frame = testManyRanges();
    const ack = try parseAck(&frame, 0);

    try std.testing.expectEqual(frame.len, ack.consumed);
}

test "zix http3 quic: flow, parseAck cut inside the ranges is Truncated" {
    try std.testing.expectError(
        Error.ZixHttp3_Flow_Truncated,
        parseAck(&testHex("020a0001"), 0),
    );
}

test "zix http3 quic: flow, parsePathData reads both frame types" {
    const challenge = try parsePathData(&testHex("1a0102030405060708"));
    const response = try parsePathData(&testHex("1b0102030405060708"));

    try std.testing.expectEqual(@as(u8, 0x01), challenge[0]);
    try std.testing.expectEqual(@as(u8, 0x08), challenge[7]);
    try std.testing.expect(pathValidates(challenge, response));
}

test "zix http3 quic: flow, pathValidates rejects a changed echo" {
    const challenge = try parsePathData(&testHex("1a0102030405060708"));
    const wrong = try parsePathData(&testHex("1b01020304050607ff"));

    try std.testing.expect(!pathValidates(challenge, wrong));
}

test "zix http3 quic: flow, parsePathData on another type is WrongType" {
    try std.testing.expectError(
        Error.ZixHttp3_Flow_WrongType,
        parsePathData(&testHex("0c0102030405060708")),
    );
}

test "zix http3 quic: flow, parsePathData below 9 bytes is Truncated" {
    try std.testing.expectError(Error.ZixHttp3_Flow_Truncated, parsePathData(&testHex("1a01")));
}

