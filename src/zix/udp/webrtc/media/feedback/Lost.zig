//! ZIX Webrtc media feedback Lost
//!
//! ### file: src/zix/udp/webrtc/media/feedback/Lost.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A walk over the sequence numbers one NACK entry names.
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

entry: Nack,
/// How far past the packet identifier the walk has gone.
step: u16 = 0,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// The next missing sequence number, or null at the end.
///
/// Return:
/// - ?u16
pub fn next(self: *Self) ?u16 {
    while (self.step <= feedback.NACK_BITMASK_REACH) {
        const at = self.step;
        self.step += 1;

        if (at == 0) return self.entry.packet_id;
        if (self.entry.bitmask & (@as(u16, 1) << @intCast(at - 1)) != 0) {
            return self.entry.packet_id +% at;
        }
    }

    return null;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc media: Lost, the packet identifier comes before the mask" {
    var lost: Self = .{ .entry = .{
        .packet_id = 100,
        .bitmask = 0b101,
    } };

    try std.testing.expectEqual(@as(?u16, 100), lost.next());
    try std.testing.expectEqual(@as(?u16, 101), lost.next());
    try std.testing.expectEqual(@as(?u16, 103), lost.next());
    try std.testing.expectEqual(@as(?u16, null), lost.next());
}

test "zix webrtc media: Lost, the walk wraps past 65535" {
    var lost: Self = .{ .entry = .{
        .packet_id = 65535,
        .bitmask = 1,
    } };

    try std.testing.expectEqual(@as(?u16, 65535), lost.next());
    try std.testing.expectEqual(@as(?u16, 0), lost.next());
}

test "zix webrtc media: Lost, the top mask bit is 16 past the identifier" {
    var lost: Self = .{ .entry = .{
        .packet_id = 0,
        .bitmask = 1 << 15,
    } };

    _ = lost.next();
    try std.testing.expectEqual(@as(?u16, 16), lost.next());
}

