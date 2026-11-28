//! ZIX Http3 quic ConnId
//!
//! ### file: src/zix/udp/http3/quic/ConnId.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A QUIC connection ID of up to 20 bytes (RFC 9000 17.2), stored inline.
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
// Fields:

/// The ID bytes, only the first `len` are set.
bytes: [20]u8 = undefined,
/// The ID length, 0 to 20.
len: u8 = 0,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Build a ConnId from bytes, cut at the 20-byte version-1 maximum.
///
/// Param:
/// source - []const u8 (the ID bytes)
///
/// Return:
/// - Self (the copied ID)
pub fn fromSlice(source: []const u8) Self {
    var id: Self = .{
        .len = @intCast(@min(source.len, 20)),
    };
    @memcpy(id.bytes[0..id.len], source[0..id.len]);

    return id;
}

/// The ID bytes.
///
/// Return:
/// - []const u8 (a view into the record)
pub fn slice(self: *const Self) []const u8 {
    return self.bytes[0..self.len];
}

/// Whether two IDs are byte equal.
///
/// Param:
/// other - *const Self (the other ID)
///
/// Return:
/// - bool (true on the same bytes)
pub fn eql(self: *const Self, other: *const Self) bool {
    return self.len == other.len and std.mem.eql(u8, self.slice(), other.slice());
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: ConnId, fromSlice keeps the bytes" {
    const id = fromSlice(&[_]u8{ 1, 2, 3, 4 });

    try std.testing.expectEqualSlices(u8, &[_]u8{ 1, 2, 3, 4 }, id.slice());
}

test "zix http3 quic: ConnId, eql compares the bytes" {
    const a = fromSlice(&[_]u8{ 1, 2, 3, 4 });
    const b = fromSlice(&[_]u8{ 1, 2, 3, 4 });
    const c = fromSlice(&[_]u8{ 1, 2, 3, 5 });

    try std.testing.expect(a.eql(&b));
    try std.testing.expect(!a.eql(&c));
}

test "zix http3 quic: ConnId, a prefix is not equal" {
    const a = fromSlice(&[_]u8{ 1, 2, 3 });
    const b = fromSlice(&[_]u8{ 1, 2, 3, 4 });

    try std.testing.expect(!a.eql(&b));
}

test "zix http3 quic: ConnId, fromSlice cuts past 20 bytes" {
    const long: [25]u8 = @splat(9);

    try std.testing.expectEqual(@as(usize, 20), fromSlice(&long).slice().len);
}

test "zix http3 quic: ConnId, an empty ID is valid" {
    const empty = fromSlice("");

    try std.testing.expectEqual(@as(usize, 0), empty.slice().len);
}

