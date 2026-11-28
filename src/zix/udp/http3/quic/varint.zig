//! ZIX Http3 quic varint
//!
//! ### file: src/zix/udp/http3/quic/varint.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The QUIC variable-length integer codec (RFC 9000 16) every length, id, and
//! offset rides on.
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

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// Fewer bytes are present than the length prefix demands
    ZixHttp3_Varint_Truncated,
};

/// One decoded integer: value plus consumed length.
pub const Varint = @import("Varint.zig");

/// Decode a variable-length integer (RFC 9000 16, Appendix A.1).
///
/// Note:
/// - The top two bits of the first byte give the base-2 log of the length.
///
/// Param:
/// data - []const u8 (the wire bytes, read from offset 0)
///
/// Return:
/// - Varint (value plus consumed length)
/// - Error.ZixHttp3_Varint_Truncated when the input is shorter than the prefix demands
pub fn read(data: []const u8) Error!Varint {
    if (data.len == 0) return Error.ZixHttp3_Varint_Truncated;

    const prefix = data[0] >> 6;
    const length: usize = @as(usize, 1) << @intCast(prefix);

    if (data.len < length) return Error.ZixHttp3_Varint_Truncated;

    var value: u64 = data[0] & 0x3f;
    for (1..length) |i| value = (value << 8) + data[i];

    return .{
        .value = value,
        .len = length,
    };
}

/// The minimal number of bytes a value needs (RFC 9000 Table 4).
///
/// Param:
/// value - u64 (the value to size)
///
/// Return:
/// - usize (1, 2, 4, or 8)
pub fn encodedLen(value: u64) usize {
    if (value <= 63) return 1;
    if (value <= 16383) return 2;
    if (value <= 1073741823) return 4;

    return 8;
}

/// Encode a value on its minimal length (RFC 9000 16).
///
/// Note:
/// - `out` must hold at least `encodedLen(value)` bytes and `value` must not
///   exceed 2^62 - 1. Every caller writes lengths, ids, and offsets below it.
///
/// Param:
/// out - []u8 (the destination)
/// value - u64 (the value to encode)
///
/// Return:
/// - usize (the number of bytes written)
pub fn write(out: []u8, value: u64) usize {
    const length = encodedLen(value);
    const prefix: u8 = switch (length) {
        1 => 0x00,
        2 => 0x40,
        4 => 0x80,
        else => 0xc0,
    };

    for (0..length) |i| out[length - 1 - i] = @truncate(value >> @intCast(8 * i));
    out[0] |= prefix;

    return length;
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

test "zix http3 quic: varint, decodes the RFC 9000 A.1 samples" {
    const eight = try read(&testHex("c2197c5eff14e88c"));
    try std.testing.expectEqual(@as(u64, 151288809941952652), eight.value);
    try std.testing.expectEqual(@as(usize, 8), eight.len);
    try std.testing.expectEqual(@as(u64, 494878333), (try read(&testHex("9d7f3e7d"))).value);
    try std.testing.expectEqual(@as(u64, 15293), (try read(&testHex("7bbd"))).value);
    try std.testing.expectEqual(@as(u64, 37), (try read(&testHex("25"))).value);
}

test "zix http3 quic: varint, decodes a non-minimal two-byte form" {
    const non_minimal = try read(&testHex("4025"));

    try std.testing.expectEqual(@as(u64, 37), non_minimal.value);
    try std.testing.expectEqual(@as(usize, 2), non_minimal.len);
}

test "zix http3 quic: varint, empty input is Truncated" {
    try std.testing.expectError(Error.ZixHttp3_Varint_Truncated, read(&[_]u8{}));
}

test "zix http3 quic: varint, a cut 8-byte form is Truncated" {
    try std.testing.expectError(Error.ZixHttp3_Varint_Truncated, read(&testHex("c2")));
}

test "zix http3 quic: varint, encodes the RFC 9000 A.1 samples" {
    var buf: [8]u8 = undefined;

    try std.testing.expectEqualSlices(u8, &testHex("25"), buf[0..write(&buf, 37)]);
    try std.testing.expectEqualSlices(u8, &testHex("7bbd"), buf[0..write(&buf, 15293)]);
    try std.testing.expectEqualSlices(u8, &testHex("9d7f3e7d"), buf[0..write(&buf, 494878333)]);
    try std.testing.expectEqualSlices(
        u8,
        &testHex("c2197c5eff14e88c"),
        buf[0..write(&buf, 151288809941952652)],
    );
}

test "zix http3 quic: varint, length steps at the RFC 9000 Table 4 bounds" {
    try std.testing.expectEqual(@as(usize, 1), encodedLen(63));
    try std.testing.expectEqual(@as(usize, 2), encodedLen(64));
    try std.testing.expectEqual(@as(usize, 2), encodedLen(16383));
    try std.testing.expectEqual(@as(usize, 4), encodedLen(16384));
    try std.testing.expectEqual(@as(usize, 4), encodedLen(1073741823));
    try std.testing.expectEqual(@as(usize, 8), encodedLen(1073741824));
}

test "zix http3 quic: varint, the largest value round trips" {
    const largest: u64 = (1 << 62) - 1;
    var buf: [8]u8 = undefined;
    const len = write(&buf, largest);
    const back = try read(buf[0..len]);

    try std.testing.expectEqual(largest, back.value);
    try std.testing.expectEqual(@as(usize, 8), back.len);
}

