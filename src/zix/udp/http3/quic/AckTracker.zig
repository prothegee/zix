//! ZIX Http3 quic AckTracker
//!
//! ### file: src/zix/udp/http3/quic/AckTracker.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The client 1-RTT packet numbers received, so the server ACKs honest ranges
//! (RFC 9000 19.3) instead of 0 to largest.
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

/// The largest packet number received.
largest_pn: u64 = 0,
/// False until the first packet.
have_largest: bool = false,
/// Bit i set means packet (largest_pn - i) arrived. 64 packets wide.
received_mask: u64 = 0,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Record a received packet number, sliding the window on a new largest.
///
/// Param:
/// pn - u64 (the packet number)
///
/// Return:
/// - void
pub fn record(self: *Self, pn: u64) void {
    if (!self.have_largest) {
        self.have_largest = true;
        self.largest_pn = pn;
        self.received_mask = 1;

        return;
    }

    if (pn > self.largest_pn) {
        const shift = pn - self.largest_pn;
        self.received_mask = if (shift >= 64) 1 else (self.received_mask << @intCast(shift)) | 1;
        self.largest_pn = pn;

        return;
    }

    const delta = self.largest_pn - pn;
    if (delta < 64) self.received_mask |= @as(u64, 1) << @intCast(delta);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: AckTracker, holds a hole then fills it" {
    var ack: Self = .{};
    try std.testing.expect(!ack.have_largest);

    ack.record(0);
    ack.record(1);
    ack.record(3);
    try std.testing.expectEqual(@as(u64, 3), ack.largest_pn);
    try std.testing.expectEqual(@as(u64, 0b1101), ack.received_mask);

    ack.record(2);
    try std.testing.expectEqual(@as(u64, 0b1111), ack.received_mask);
}

test "zix http3 quic: AckTracker, a jump past 64 restarts the window" {
    var ack: Self = .{};
    ack.record(0);
    ack.record(1);
    ack.record(100);

    try std.testing.expectEqual(@as(u64, 100), ack.largest_pn);
    try std.testing.expectEqual(@as(u64, 1), ack.received_mask);
}

test "zix http3 quic: AckTracker, a packet older than the window is ignored" {
    var ack: Self = .{};
    ack.record(100);
    ack.record(10);

    try std.testing.expectEqual(@as(u64, 1), ack.received_mask);
}

test "zix http3 quic: AckTracker, a duplicate leaves the mask unchanged" {
    var ack: Self = .{};
    ack.record(5);
    ack.record(5);

    try std.testing.expectEqual(@as(u64, 1), ack.received_mask);
    try std.testing.expectEqual(@as(u64, 5), ack.largest_pn);
}

test "zix http3 quic: AckTracker, the largest u64 packet number is recorded" {
    var ack: Self = .{};
    ack.record(std.math.maxInt(u64) - 1);
    ack.record(std.math.maxInt(u64));

    try std.testing.expectEqual(@as(u64, 0b11), ack.received_mask);
}

