//! ZIX Webrtc sctp congestion Window
//!
//! ### file: src/zix/udp/webrtc/sctp/congestion/Window.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One association's congestion state.
//!
//! ### note:
//!
//! Usage:
//! ```zig
//! var window = Window.init(.{ .path_max_bytes = 1200 });
//!
//! const room = window.available(in_flight, peer_rwnd);
//! // ... send up to `room` bytes, then on the SACK:
//! window.onAck(newly_acked_bytes, flight_before_the_sack);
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
const Config = @import("Config.zig");
const Phase = @import("phase.zig").Phase;
const congestion = @import("../congestion.zig");

// --------------------------------------------------------- //
// Fields:

path_max_bytes: usize,
/// How many unacknowledged bytes are allowed on the path.
cwnd: usize,
/// The boundary between the two growth rules.
ssthresh: usize,
/// Progress towards the next one-packet increase, used in congestion avoidance only.
partial_bytes_acked: usize,
/// Set while recovering from a fast retransmit, when the window must not shrink again.
in_fast_recovery: bool,
/// Whether the idle reduction has already been applied since the last send.
idle_reduced: bool,

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// Half the window, but never below four packets.
fn reducedThreshold(self: Self) usize {
    return @max(self.cwnd / 2, congestion.REDUCED_WINDOW_PACKETS * self.path_max_bytes);
}

// --------------------------------------------------------- //
// Public:

/// Start a fresh window.
///
/// Param:
/// config - Config
///
/// Return:
/// - Window
pub fn init(config: Config) Self {
    return .{
        .path_max_bytes = config.path_max_bytes,
        .cwnd = congestion.initialWindow(config.path_max_bytes),
        .ssthresh = config.initial_ssthresh,
        .partial_bytes_acked = 0,
        .in_fast_recovery = false,
        .idle_reduced = false,
    };
}

/// Which growth rule applies right now.
///
/// Return:
/// - Phase
pub fn phase(self: Self) Phase {
    return if (self.cwnd <= self.ssthresh) .SLOW_START else .CONGESTION_AVOIDANCE;
}

/// How many more bytes may be put on the path.
///
/// Note:
/// - Bounded by the peer's advertised window as well as this one. The window says what the
///   path will carry, the peer's says what it will hold.
///
/// Param:
/// in_flight - usize (bytes already sent and not yet acknowledged)
/// peer_rwnd - usize (the peer's last advertised receive window)
///
/// Return:
/// - usize, zero when there is no room
pub fn available(self: Self, in_flight: usize, peer_rwnd: usize) usize {
    return @min(self.cwnd, peer_rwnd) -| in_flight;
}

/// Account for data that has just been acknowledged.
///
/// Note:
/// - `flight_before` is how much was outstanding when the acknowledgement arrived, before
///   this data was removed. The window only grows when that number had reached the window,
///   which is the RFC's "fully utilized" condition.
///
/// Param:
/// acked_bytes - usize (newly acknowledged, chunk headers and padding included)
/// flight_before - usize (bytes outstanding just before this acknowledgement)
///
/// Return:
/// - void
pub fn onAck(self: *Self, acked_bytes: usize, flight_before: usize) void {
    self.idle_reduced = false;

    const fully_used = flight_before >= self.cwnd;

    if (self.phase() == .SLOW_START) {
        if (!fully_used or self.in_fast_recovery) return;

        // Capped at one packet per acknowledgement, which is what stops a peer splitting its
        // acknowledgements into slivers to inflate the window (RFC 9260 7.2.1).
        self.cwnd += @min(acked_bytes, self.path_max_bytes);

        return;
    }

    self.partial_bytes_acked += acked_bytes;

    if (!fully_used) {
        self.partial_bytes_acked = @min(self.partial_bytes_acked, self.cwnd);

        return;
    }

    if (self.partial_bytes_acked >= self.cwnd) {
        self.partial_bytes_acked -= self.cwnd;
        self.cwnd += self.path_max_bytes;
    }
}

/// Everything sent has been acknowledged, so there is no partial progress to carry.
///
/// Return:
/// - void
pub fn onFullyAcked(self: *Self) void {
    self.partial_bytes_acked = 0;
}

/// Loss reported by gap blocks, so the window halves (RFC 9260 7.2.3).
///
/// Note:
/// - Does nothing while already in fast recovery. One loss episode reduces the window once,
///   however many chunks it covered.
///
/// Return:
/// - void
pub fn onLoss(self: *Self) void {
    if (self.in_fast_recovery) return;

    self.ssthresh = self.reducedThreshold();
    self.cwnd = self.ssthresh;
    self.partial_bytes_acked = 0;
}

/// The retransmission timer expired, so the window drops to a single packet.
///
/// Return:
/// - void
pub fn onTimeout(self: *Self) void {
    self.ssthresh = self.reducedThreshold();
    self.cwnd = self.path_max_bytes;
    self.partial_bytes_acked = 0;
    self.in_fast_recovery = false;
}

/// Nothing has been sent for a whole retransmission timeout (RFC 9260 7.2.1).
///
/// Note:
/// - Applies once per idle period. What the window learned about the path has expired, but
///   the threshold keeps the knowledge so recovery is not from scratch.
///
/// Return:
/// - void
pub fn onIdle(self: *Self) void {
    if (self.idle_reduced) return;

    self.ssthresh = self.cwnd;
    self.cwnd = @max(self.cwnd / 2, congestion.REDUCED_WINDOW_PACKETS * self.path_max_bytes);
    self.idle_reduced = true;
}

/// Enter fast recovery, which pins the window until the exit point is acknowledged.
///
/// Return:
/// - void
pub fn enterFastRecovery(self: *Self) void {
    self.in_fast_recovery = true;
}

/// Leave fast recovery.
///
/// Return:
/// - void
pub fn exitFastRecovery(self: *Self) void {
    self.in_fast_recovery = false;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const path: usize = 1200;

test "zix webrtc sctp: congestion init, a fresh window is in slow start" {
    const window = Self.init(.{ .path_max_bytes = path });

    try std.testing.expectEqual(Phase.SLOW_START, window.phase());
    try std.testing.expectEqual(@as(usize, 4404), window.cwnd);
    try std.testing.expectEqual(@as(usize, 0), window.partial_bytes_acked);
}

test "zix webrtc sctp: congestion room, the smaller of the two windows decides" {
    const window = Self.init(.{ .path_max_bytes = path });

    try std.testing.expectEqual(@as(usize, 4404), window.available(0, 65536));
    try std.testing.expectEqual(@as(usize, 1404), window.available(3000, 65536));

    // A peer with a small receive window caps it regardless of the path.
    try std.testing.expectEqual(@as(usize, 2000), window.available(0, 2000));
    try std.testing.expectEqual(@as(usize, 0), window.available(5000, 65536));
}

test "zix webrtc sctp: congestion slow start, a full window grows by the acknowledged bytes" {
    var window = Self.init(.{ .path_max_bytes = path });
    const before = window.cwnd;

    window.onAck(1000, before);

    try std.testing.expectEqual(before + 1000, window.cwnd);
}

test "zix webrtc sctp: congestion slow start, growth is capped at one packet per ack" {
    var window = Self.init(.{ .path_max_bytes = path });
    const before = window.cwnd;

    window.onAck(4404, before);

    // Without the cap a peer could acknowledge a whole window and double it in one step.
    try std.testing.expectEqual(before + path, window.cwnd);
}

test "zix webrtc sctp: congestion slow start, a window that was not full does not grow" {
    var window = Self.init(.{ .path_max_bytes = path });
    const before = window.cwnd;

    window.onAck(1000, 1000);

    try std.testing.expectEqual(before, window.cwnd);
}

test "zix webrtc sctp: congestion slow start, no growth while in fast recovery" {
    var window = Self.init(.{ .path_max_bytes = path });
    window.enterFastRecovery();

    const before = window.cwnd;
    window.onAck(1000, before);

    try std.testing.expectEqual(before, window.cwnd);
}

test "zix webrtc sctp: congestion phase, crossing the threshold switches the growth rule" {
    var window = Self.init(.{
        .path_max_bytes = path,
        .initial_ssthresh = 5000,
    });

    try std.testing.expectEqual(Phase.SLOW_START, window.phase());

    window.onAck(1000, window.cwnd);

    try std.testing.expectEqual(@as(usize, 5404), window.cwnd);
    try std.testing.expectEqual(Phase.CONGESTION_AVOIDANCE, window.phase());
}

test "zix webrtc sctp: congestion avoidance, a full window of acknowledgements adds one packet" {
    var window = Self.init(.{
        .path_max_bytes = path,
        .initial_ssthresh = 1000,
    });
    const before = window.cwnd;

    window.onAck(before, before);

    try std.testing.expectEqual(before + path, window.cwnd);
    try std.testing.expectEqual(@as(usize, 0), window.partial_bytes_acked);
}

test "zix webrtc sctp: congestion avoidance, progress accumulates until it reaches the window" {
    var window = Self.init(.{
        .path_max_bytes = path,
        .initial_ssthresh = 1000,
    });
    const before = window.cwnd;

    window.onAck(2000, before);
    try std.testing.expectEqual(before, window.cwnd);
    try std.testing.expectEqual(@as(usize, 2000), window.partial_bytes_acked);

    window.onAck(2500, before);

    // 4500 covers the 4404 window, so one packet is added and the remainder carries over.
    try std.testing.expectEqual(before + path, window.cwnd);
    try std.testing.expectEqual(@as(usize, 96), window.partial_bytes_acked);
}

test "zix webrtc sctp: congestion avoidance, progress on a window that was not full is capped" {
    var window = Self.init(.{
        .path_max_bytes = path,
        .initial_ssthresh = 1000,
    });

    window.onAck(9000, 100);

    try std.testing.expectEqual(window.cwnd, window.partial_bytes_acked);
    try std.testing.expectEqual(@as(usize, 4404), window.cwnd);
}

test "zix webrtc sctp: congestion avoidance, a fully drained queue clears the progress" {
    var window = Self.init(.{
        .path_max_bytes = path,
        .initial_ssthresh = 1000,
    });
    window.onAck(2000, window.cwnd);

    window.onFullyAcked();

    try std.testing.expectEqual(@as(usize, 0), window.partial_bytes_acked);
}

test "zix webrtc sctp: congestion loss, the window halves and the threshold follows it" {
    var window = Self.init(.{ .path_max_bytes = path });
    window.cwnd = 20_000;

    window.onLoss();

    try std.testing.expectEqual(@as(usize, 10_000), window.cwnd);
    try std.testing.expectEqual(@as(usize, 10_000), window.ssthresh);
    try std.testing.expectEqual(@as(usize, 0), window.partial_bytes_acked);
}

test "zix webrtc sctp: congestion loss, the window never halves below four packets" {
    var window = Self.init(.{ .path_max_bytes = path });
    window.cwnd = 2_000;

    window.onLoss();

    try std.testing.expectEqual(4 * path, window.cwnd);
}

test "zix webrtc sctp: congestion loss, a second loss inside one recovery does not halve again" {
    var window = Self.init(.{ .path_max_bytes = path });
    window.cwnd = 20_000;

    window.onLoss();
    window.enterFastRecovery();
    window.onLoss();

    try std.testing.expectEqual(@as(usize, 10_000), window.cwnd);

    window.exitFastRecovery();
    window.onLoss();

    try std.testing.expectEqual(@as(usize, 5_000), window.cwnd);
}

test "zix webrtc sctp: congestion timeout, the window drops to a single packet" {
    var window = Self.init(.{ .path_max_bytes = path });
    window.cwnd = 20_000;
    window.enterFastRecovery();

    window.onTimeout();

    try std.testing.expectEqual(path, window.cwnd);
    try std.testing.expectEqual(@as(usize, 10_000), window.ssthresh);
    try std.testing.expect(!window.in_fast_recovery);
}

test "zix webrtc sctp: congestion timeout, the window is back in slow start afterwards" {
    var window = Self.init(.{ .path_max_bytes = path });
    window.cwnd = 20_000;
    window.ssthresh = 20_000;

    window.onTimeout();

    try std.testing.expectEqual(Phase.SLOW_START, window.phase());
}

test "zix webrtc sctp: congestion idle, a quiet period halves the window once" {
    var window = Self.init(.{ .path_max_bytes = path });
    window.cwnd = 20_000;

    window.onIdle();

    try std.testing.expectEqual(@as(usize, 10_000), window.cwnd);
    try std.testing.expectEqual(@as(usize, 20_000), window.ssthresh);

    // Staying idle does not keep halving it, the reduction is once per idle period.
    window.onIdle();
    try std.testing.expectEqual(@as(usize, 10_000), window.cwnd);
}

test "zix webrtc sctp: congestion idle, sending again arms the next reduction" {
    var window = Self.init(.{ .path_max_bytes = path });
    window.cwnd = 20_000;

    window.onIdle();
    window.onAck(100, 100);
    window.onIdle();

    try std.testing.expectEqual(@as(usize, 5_000), window.cwnd);
}

test "zix webrtc sctp: congestion idle, the window never halves below four packets" {
    var window = Self.init(.{ .path_max_bytes = path });
    window.cwnd = 5_000;

    window.onIdle();

    try std.testing.expectEqual(4 * path, window.cwnd);
}

