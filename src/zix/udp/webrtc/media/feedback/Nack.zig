//! ZIX Webrtc media feedback Nack
//!
//! ### file: src/zix/udp/webrtc/media/feedback/Nack.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One NACK entry: a first missing sequence number and a mask of the 16 that follow.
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
const Lost = @import("Lost.zig");
const feedback = @import("../feedback.zig");

// --------------------------------------------------------- //
// Fields:

/// The first sequence number this entry reports missing.
packet_id: u16,
/// Bit 0 means packet_id + 1 is missing, bit 15 means packet_id + 16 is.
bitmask: u16,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Whether this entry reports a sequence number missing.
///
/// Param:
/// sequence - u16
///
/// Return:
/// - bool
pub fn reports(self: Self, sequence: u16) bool {
    const distance = sequence -% self.packet_id;

    if (distance == 0) return true;
    if (distance > feedback.NACK_BITMASK_REACH) return false;

    return self.bitmask & (@as(u16, 1) << @intCast(distance - 1)) != 0;
}

/// How many sequence numbers this entry reports missing.
///
/// Return:
/// - usize
pub fn count(self: Self) usize {
    return 1 + @popCount(self.bitmask);
}

/// A walk over the sequence numbers this entry reports, in order.
///
/// Return:
/// - Lost
pub fn lost(self: Self) Lost {
    return .{ .entry = self };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc media: feedback nack, one entry names seventeen sequence numbers" {
    // Packet identifier 100 with every bitmask bit set: 100 through 116.
    const entry = Self{
        .packet_id = 100,
        .bitmask = 0xFFFF,
    };

    try std.testing.expectEqual(@as(usize, 17), entry.count());
    try std.testing.expect(entry.reports(100));
    try std.testing.expect(entry.reports(116));
    try std.testing.expect(!entry.reports(117));
    try std.testing.expect(!entry.reports(99));
}

test "zix webrtc media: feedback nack, the lowest bit is the number right after the identifier" {
    // The easy mistake is reading the mask the other way round, which reports 116 instead of
    // 101.
    const entry = Self{
        .packet_id = 100,
        .bitmask = 0x0001,
    };

    try std.testing.expect(entry.reports(101));
    try std.testing.expect(!entry.reports(116));

    const highest = Self{
        .packet_id = 100,
        .bitmask = 0x8000,
    };
    try std.testing.expect(highest.reports(116));
    try std.testing.expect(!highest.reports(101));
}

test "zix webrtc media: feedback nack, an entry with an empty mask names one number" {
    const entry = Self{
        .packet_id = 7,
        .bitmask = 0,
    };

    try std.testing.expectEqual(@as(usize, 1), entry.count());
    try std.testing.expect(entry.reports(7));
    try std.testing.expect(!entry.reports(8));
}

test "zix webrtc media: feedback nack, a run crossing the sequence wrap is still one entry" {
    // 65533, 65534, 65535, 0, 1 are consecutive on the wire.
    const entry = Self{
        .packet_id = 65533,
        .bitmask = 0x000F,
    };

    try std.testing.expect(entry.reports(65533));
    try std.testing.expect(entry.reports(65535));
    try std.testing.expect(entry.reports(0));
    try std.testing.expect(entry.reports(1));
    try std.testing.expect(!entry.reports(2));
}

test "zix webrtc media: feedback lost, the walk gives every number the entry names" {
    var walk = (Self{
        .packet_id = 200,
        .bitmask = 0x0005,
    }).lost();

    try std.testing.expectEqual(@as(u16, 200), walk.next().?);
    try std.testing.expectEqual(@as(u16, 201), walk.next().?);
    try std.testing.expectEqual(@as(u16, 203), walk.next().?);
    try std.testing.expect(walk.next() == null);
}

test "zix webrtc media: feedback lost, the walk wraps with the sequence numbers" {
    var walk = (Self{
        .packet_id = 65535,
        .bitmask = 0x0003,
    }).lost();

    try std.testing.expectEqual(@as(u16, 65535), walk.next().?);
    try std.testing.expectEqual(@as(u16, 0), walk.next().?);
    try std.testing.expectEqual(@as(u16, 1), walk.next().?);
    try std.testing.expect(walk.next() == null);
}

