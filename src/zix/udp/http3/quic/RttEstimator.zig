//! ZIX Http3 quic RttEstimator
//!
//! ### file: src/zix/udp/http3/quic/RttEstimator.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The RTT estimator of one path (RFC 9002 5): latest, smoothed, and min RTT plus
//! the variation, in microseconds.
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

/// The smoothed RTT.
smoothed_rtt: u64 = 0,
/// The RTT variation.
rttvar: u64 = 0,
/// The smallest sample seen.
min_rtt: u64 = 0,
/// False until the first sample.
has_sample: bool = false,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Fold one RTT sample into the estimate (RFC 9002 5.1 to 5.3).
///
/// Note:
/// - The first sample resets the estimator. Later samples subtract the ack delay
///   when that keeps the sample at or above min_rtt.
///
/// Param:
/// latest_rtt - u64 (ack time minus send time of the largest acked)
/// ack_delay - u64 (the peer reported delay)
/// max_ack_delay - u64 (the peer's advertised maximum)
/// handshake_confirmed - bool (caps ack_delay at max_ack_delay when true)
///
/// Return:
/// - void
pub fn onSample(
    self: *Self,
    latest_rtt: u64,
    ack_delay: u64,
    max_ack_delay: u64,
    handshake_confirmed: bool,
) void {
    if (!self.has_sample) {
        self.min_rtt = latest_rtt;
        self.smoothed_rtt = latest_rtt;
        self.rttvar = latest_rtt / 2;
        self.has_sample = true;

        return;
    }

    self.min_rtt = @min(self.min_rtt, latest_rtt);

    const delay = if (handshake_confirmed) @min(ack_delay, max_ack_delay) else ack_delay;
    const adjusted = if (latest_rtt >= self.min_rtt + delay) latest_rtt - delay else latest_rtt;

    self.smoothed_rtt = (7 * self.smoothed_rtt + adjusted) / 8;
    const sample = if (self.smoothed_rtt > adjusted)
        self.smoothed_rtt - adjusted
    else
        adjusted - self.smoothed_rtt;
    self.rttvar = (3 * self.rttvar + sample) / 4;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: RttEstimator, the first sample resets the estimate" {
    var rtt: Self = .{};
    rtt.onSample(100_000, 0, 25_000, true);

    try std.testing.expectEqual(@as(u64, 100_000), rtt.smoothed_rtt);
    try std.testing.expectEqual(@as(u64, 50_000), rtt.rttvar);
    try std.testing.expectEqual(@as(u64, 100_000), rtt.min_rtt);
}

test "zix http3 quic: RttEstimator, a later sample follows RFC 9002 5.3" {
    var rtt: Self = .{};
    rtt.onSample(100_000, 0, 25_000, true);
    rtt.onSample(120_000, 10_000, 25_000, true);

    try std.testing.expectEqual(@as(u64, 100_000), rtt.min_rtt);
    try std.testing.expectEqual(@as(u64, 101_250), rtt.smoothed_rtt);
    try std.testing.expectEqual(@as(u64, 39_687), rtt.rttvar);
}

test "zix http3 quic: RttEstimator, the delay is not subtracted below min_rtt" {
    var rtt: Self = .{};
    rtt.onSample(100_000, 0, 25_000, true);
    rtt.onSample(105_000, 50_000, 50_000, true);

    try std.testing.expectEqual(@as(u64, (7 * 100_000 + 105_000) / 8), rtt.smoothed_rtt);
}

test "zix http3 quic: RttEstimator, a confirmed handshake caps the delay" {
    var rtt: Self = .{};
    rtt.onSample(100_000, 0, 20_000, true);
    rtt.onSample(200_000, 80_000, 20_000, true);

    try std.testing.expectEqual(@as(u64, (7 * 100_000 + 180_000) / 8), rtt.smoothed_rtt);
}

test "zix http3 quic: RttEstimator, before confirmation the delay is not capped" {
    var rtt: Self = .{};
    rtt.onSample(100_000, 0, 20_000, false);
    rtt.onSample(200_000, 80_000, 20_000, false);

    try std.testing.expectEqual(@as(u64, (7 * 100_000 + 120_000) / 8), rtt.smoothed_rtt);
}

