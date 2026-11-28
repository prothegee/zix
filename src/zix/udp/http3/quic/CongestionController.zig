//! ZIX Http3 quic CongestionController
//!
//! ### file: src/zix/udp/http3/quic/CongestionController.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The NewReno congestion controller (RFC 9002 7.3), in bytes.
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
const recovery = @import("recovery.zig");

// --------------------------------------------------------- //
// Fields:

/// The path MTU estimate, the congestion avoidance step.
max_datagram_size: u64,
/// The congestion window in bytes.
congestion_window: u64,
/// The slow start threshold in bytes.
ssthresh: u64,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Start in slow start (RFC 9002 7.3, B.3).
///
/// Note:
/// - The window is floored at `recovery.minimumWindow`. A caller may start above
///   the RFC `recovery.initialWindow` (config.initial_window_packets).
///
/// Param:
/// max_datagram_size - u64 (the path MTU estimate)
/// initial_window - u64 (the starting window in bytes)
///
/// Return:
/// - Self (unbounded ssthresh)
pub fn init(max_datagram_size: u64, initial_window: u64) Self {
    return .{
        .max_datagram_size = max_datagram_size,
        .congestion_window = @max(initial_window, recovery.minimumWindow(max_datagram_size)),
        .ssthresh = std.math.maxInt(u64),
    };
}

/// Whether the controller is in slow start (RFC 9002 7.3.1).
///
/// Return:
/// - bool (true below ssthresh)
pub fn inSlowStart(self: Self) bool {
    return self.congestion_window < self.ssthresh;
}

/// Grow the window on newly acknowledged bytes (RFC 9002 7.3.1, 7.3.3): slow start
/// adds the bytes, congestion avoidance one datagram per window.
///
/// Param:
/// acked - u64 (the acknowledged bytes)
///
/// Return:
/// - void
pub fn onAckedBytes(self: *Self, acked: u64) void {
    if (self.inSlowStart()) {
        self.congestion_window += acked;

        return;
    }

    self.congestion_window += self.max_datagram_size * acked / self.congestion_window;
}

/// React to a congestion event (RFC 9002 7.3.2): halve into ssthresh, floored at
/// the minimum window.
///
/// Return:
/// - void
pub fn onCongestionEvent(self: *Self) void {
    self.ssthresh = self.congestion_window / 2;
    self.congestion_window = @max(self.ssthresh, recovery.minimumWindow(self.max_datagram_size));
}

/// Collapse to the minimum window on persistent congestion (RFC 9002 7.6).
///
/// Return:
/// - void
pub fn onPersistentCongestion(self: *Self) void {
    self.congestion_window = recovery.minimumWindow(self.max_datagram_size);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: CongestionController, starts in slow start" {
    const cc = init(1200, recovery.initialWindow(1200));

    try std.testing.expect(cc.inSlowStart());
    try std.testing.expectEqual(@as(u64, 12_000), cc.congestion_window);
}

test "zix http3 quic: CongestionController, slow start adds the acked bytes" {
    var cc = init(1200, recovery.initialWindow(1200));
    cc.onAckedBytes(1200);

    try std.testing.expectEqual(@as(u64, 13_200), cc.congestion_window);
}

test "zix http3 quic: CongestionController, a congestion event halves the window" {
    var cc = init(1200, 13_200);
    cc.onCongestionEvent();

    try std.testing.expectEqual(@as(u64, 6600), cc.ssthresh);
    try std.testing.expectEqual(@as(u64, 6600), cc.congestion_window);
    try std.testing.expect(!cc.inSlowStart());
}

test "zix http3 quic: CongestionController, avoidance adds one datagram per window" {
    var cc = init(1200, 13_200);
    cc.onCongestionEvent();
    cc.onAckedBytes(1200);

    try std.testing.expectEqual(@as(u64, 6600 + 1200 * 1200 / 6600), cc.congestion_window);
}

test "zix http3 quic: CongestionController, persistent congestion collapses to the minimum" {
    var cc = init(1200, 13_200);
    cc.onPersistentCongestion();

    try std.testing.expectEqual(@as(u64, 2400), cc.congestion_window);
}

test "zix http3 quic: CongestionController, a configured window starts above the RFC ceiling" {
    const wide = init(1200, 64 * 1200);

    try std.testing.expectEqual(@as(u64, 76_800), wide.congestion_window);
    try std.testing.expect(wide.inSlowStart());
}

test "zix http3 quic: CongestionController, a tiny window floors at the minimum" {
    const tiny = init(1200, 500);

    try std.testing.expectEqual(recovery.minimumWindow(1200), tiny.congestion_window);
}

test "zix http3 quic: CongestionController, the event floors at the minimum window" {
    var cc = init(1200, 2400);
    cc.onCongestionEvent();

    try std.testing.expectEqual(@as(u64, 2400), cc.congestion_window);
}

