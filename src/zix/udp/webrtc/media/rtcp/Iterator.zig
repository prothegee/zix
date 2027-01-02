//! ZIX Webrtc media rtcp Iterator
//!
//! ### file: src/zix/udp/webrtc/media/rtcp/Iterator.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A walk over the packets in one compound datagram.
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
const Packet = @import("Packet.zig");
const rtcp = @import("../rtcp.zig");

// --------------------------------------------------------- //
// Fields:

/// The whole datagram.
bytes: []const u8,
/// Where the next packet starts.
pos: usize = 0,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// The next packet, or null at the end.
///
/// Note:
/// - Infallible, because `validate` has already bounds-checked every packet. Building one of
///   these by hand over unvalidated bytes is what `begin` exists to prevent.
///
/// Return:
/// - ?Packet borrowing the datagram
pub fn next(self: *Self) ?Packet {
    if (self.pos + rtcp.HEADER_LEN > self.bytes.len) return null;

    const at = self.pos;
    const total = rtcp.packetLen(self.bytes[at..]);

    if (at + total > self.bytes.len) return null;

    self.pos = at + total;

    return .{
        .has_padding = self.bytes[at] & 0x20 != 0,
        .count = @intCast(self.bytes[at] & 0x1F),
        .packet_type = @fromBackingInt(@intCast(self.bytes[at + 1])),
        .bytes = self.bytes[at..][0..total],
        .body = self.bytes[at + rtcp.HEADER_LEN ..][0 .. total - rtcp.HEADER_LEN],
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc media: rtcp Iterator, walks a compound packet" {
    // Two empty receiver reports, each with only the reporter identifier.
    const bytes = [_]u8{ 0x80, 201, 0, 1, 0, 0, 0, 1, 0x81, 201, 0, 1, 0, 0, 0, 2 };
    var walk: Self = .{ .bytes = &bytes };

    try std.testing.expectEqual(@as(u5, 0), walk.next().?.count);

    const second = walk.next().?;
    try std.testing.expectEqual(@as(u5, 1), second.count);
    try std.testing.expectEqual(@as(u8, 2), second.body[3]);
    try std.testing.expect(walk.next() == null);
}

test "zix webrtc media: rtcp Iterator, a length past the datagram ends the walk" {
    var walk: Self = .{ .bytes = &.{ 0x80, 201, 0, 9, 0, 0, 0, 1 } };

    try std.testing.expect(walk.next() == null);
}

test "zix webrtc media: rtcp Iterator, the padding bit is read" {
    var walk: Self = .{ .bytes = &.{ 0xA0, 201, 0, 0 } };

    try std.testing.expect(walk.next().?.has_padding);
}

