//! ZIX Webrtc media feedback Entries
//!
//! ### file: src/zix/udp/webrtc/media/feedback/Entries.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A walk over the NACK entries in one feedback packet.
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
const Nack = @import("Nack.zig");
const feedback = @import("../feedback.zig");

// --------------------------------------------------------- //
// Fields:

/// The feedback control information, four bytes per entry.
fci: []const u8,
pos: usize = 0,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// The next entry, or null at the end.
///
/// Return:
/// - ?Nack
pub fn next(self: *Self) ?Nack {
    if (self.pos + feedback.NACK_ENTRY_LEN > self.fci.len) return null;

    const at = self.pos;
    self.pos += feedback.NACK_ENTRY_LEN;

    return .{
        .packet_id = std.mem.readInt(u16, self.fci[at..][0..2], .big),
        .bitmask = std.mem.readInt(u16, self.fci[at + 2 ..][0..2], .big),
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc media: feedback Entries, reads each four byte entry" {
    var entries: Self = .{ .fci = &.{ 0, 1, 0, 2, 0, 3, 0, 4 } };

    const first = entries.next().?;
    try std.testing.expectEqual(@as(u16, 1), first.packet_id);
    try std.testing.expectEqual(@as(u16, 2), first.bitmask);
    try std.testing.expectEqual(@as(u16, 3), entries.next().?.packet_id);
    try std.testing.expect(entries.next() == null);
}

test "zix webrtc media: feedback Entries, a cut last entry is not read" {
    var entries: Self = .{ .fci = &.{ 0, 1, 0 } };

    try std.testing.expect(entries.next() == null);
}

