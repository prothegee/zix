//! ZIX Webrtc sctp chunk Iterator
//!
//! ### file: src/zix/udp/webrtc/sctp/chunk/Iterator.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Walks the chunks of a validated region.
//!
//! ### note:
//!
//! - Only construct this over a region `validate` has accepted. It reads lengths without
//!   rechecking them.
//!
//! Usage:
//! ```zig
//! try chunk.validate(region);
//!
//! var iterator = chunk.Iterator{ .region = region };
//! while (iterator.next()) |item| {
//!     if (item.kind == .DATA) handle(item.value);
//! }
//! ```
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
const Chunk = @import("Chunk.zig");
const Type = @import("type.zig").Type;
const chunk = @import("../chunk.zig");

// --------------------------------------------------------- //
// Fields:

region: []const u8,
pos: usize = 0,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// The next chunk, or null at the end of the region.
///
/// Return:
/// - ?Chunk
pub fn next(self: *Self) ?Chunk {
    if (self.region.len - self.pos < chunk.HEADER_LEN) return null;

    const start = self.pos;
    const kind: Type = @fromBackingInt(@intCast(self.region[start]));
    const flags = self.region[start + 1];
    const len = std.mem.readInt(u16, self.region[start + 2 ..][0..2], .big);
    const advance = chunk.paddedLen(len);

    self.pos += if (self.region.len - start < advance) self.region.len - start else advance;

    return .{
        .kind = kind,
        .flags = flags,
        .value = self.region[start + chunk.HEADER_LEN ..][0 .. len - chunk.HEADER_LEN],
        .offset = start,
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: chunk write, a header and value round trip through the iterator" {
    var buf: [16]u8 = undefined;
    const written = try chunk.write(&buf, .COOKIE_ACK, 0, &.{});

    try std.testing.expectEqual(@as(usize, 4), written.len);
    try std.testing.expectEqualSlices(u8, &.{ 11, 0, 0, 4 }, written);

    try chunk.validate(written);

    var iterator = Self{ .region = written };
    const item = iterator.next().?;

    try std.testing.expectEqual(Type.COOKIE_ACK, item.kind);
    try std.testing.expectEqual(@as(usize, 0), item.value.len);
    try std.testing.expect(iterator.next() == null);
}

test "zix webrtc sctp: chunk write, an unaligned value is zero padded" {
    var buf: [16]u8 = undefined;
    const written = try chunk.write(&buf, .COOKIE_ECHO, 0, "abcde");

    try std.testing.expectEqual(@as(usize, 12), written.len);
    try std.testing.expectEqual(@as(u16, 9), std.mem.readInt(u16, written[2..4], .big));
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0 }, written[9..12]);

    var iterator = Self{ .region = written };
    const item = iterator.next().?;

    try std.testing.expectEqualStrings("abcde", item.value);
}

test "zix webrtc sctp: chunk iterator, three bundled chunks come out in order" {
    var buf: [32]u8 = undefined;
    var pos: usize = 0;

    pos += (try chunk.write(buf[pos..], .SACK, 0, &.{ 1, 2, 3, 4 })).len;
    pos += (try chunk.write(buf[pos..], .HEARTBEAT, 0, "ab")).len;
    pos += (try chunk.write(buf[pos..], .COOKIE_ACK, 0, &.{})).len;

    const region = buf[0..pos];
    try chunk.validate(region);

    var iterator = Self{ .region = region };
    const first = iterator.next().?;
    const second = iterator.next().?;
    const third = iterator.next().?;

    try std.testing.expectEqual(Type.SACK, first.kind);
    try std.testing.expectEqual(@as(usize, 0), first.offset);
    try std.testing.expectEqual(Type.HEARTBEAT, second.kind);
    try std.testing.expectEqual(@as(usize, 8), second.offset);
    try std.testing.expectEqualStrings("ab", second.value);
    try std.testing.expectEqual(Type.COOKIE_ACK, third.kind);
    try std.testing.expectEqual(@as(usize, 16), third.offset);
    try std.testing.expect(iterator.next() == null);
}

test "zix webrtc sctp: chunk validate, the last chunk may arrive without its padding" {
    var buf: [16]u8 = undefined;
    const first = try chunk.write(&buf, .COOKIE_ACK, 0, &.{});
    _ = try chunk.write(buf[first.len..], .HEARTBEAT, 0, "ab");

    // 4 for the first chunk, then 6 of a 6-byte chunk whose 2 padding bytes were left off.
    const region = buf[0..10];
    try chunk.validate(region);

    var iterator = Self{ .region = region };
    _ = iterator.next().?;
    const second = iterator.next().?;

    try std.testing.expectEqualStrings("ab", second.value);
    try std.testing.expect(iterator.next() == null);
}

test "zix webrtc sctp: chunk validate, an empty region is accepted" {
    // Whether a packet is allowed to carry no chunks is a packet rule, not a framing one.
    try chunk.validate(&.{});

    var iterator = Self{ .region = &.{} };
    try std.testing.expect(iterator.next() == null);
}

