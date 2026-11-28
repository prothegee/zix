//! ZIX Http3 quic recovery
//!
//! ### file: src/zix/udp/http3/quic/recovery.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! QUIC loss detection and congestion control (RFC 9002): the RFC constants, the
//! loss thresholds, the Probe Timeout, and the window bounds.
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
const clock = @import("../clock.zig");

// --------------------------------------------------------- //
// Public:

/// The RTT estimator of one path.
pub const RttEstimator = @import("RttEstimator.zig");

/// The NewReno congestion controller.
pub const CongestionController = @import("CongestionController.zig");

/// The local timer granularity (RFC 9002 6.1.2): 1 ms, in microseconds.
pub const GRANULARITY_US: u64 = 1000;

/// The packet reordering threshold (RFC 9002 6.1.1).
pub const PACKET_THRESHOLD: u64 = 3;

/// The persistent congestion duration multiplier (RFC 9002 7.6).
pub const PERSISTENT_CONGESTION_THRESHOLD: u64 = 3;

/// The initial RTT before a sample exists (RFC 9002 6.2.2), in microseconds.
pub const INITIAL_RTT_US: u64 = 333_000;

/// The peer's max_ack_delay when it advertises none (RFC 9000 18.2), in
/// microseconds. The client's value is not parsed, this is the RFC default.
pub const DEFAULT_MAX_ACK_DELAY_US: u64 = 25_000;

/// The monotonic clock in microseconds, the timebase of every RTT sample.
pub const nowUs = clock.nowUs;

/// The time threshold for loss (RFC 9002 6.1.2): max(9/8 of max(smoothed, latest),
/// the granularity).
///
/// Param:
/// smoothed_rtt - u64 (microseconds)
/// latest_rtt - u64 (microseconds)
///
/// Return:
/// - u64 (microseconds)
pub fn lossTimeThreshold(smoothed_rtt: u64, latest_rtt: u64) u64 {
    const base = @max(smoothed_rtt, latest_rtt);

    return @max(9 * base / 8, GRANULARITY_US);
}

/// Whether a packet is lost (RFC 9002 6.1): sent before the largest acked, and
/// PACKET_THRESHOLD numbers earlier or past the time threshold.
///
/// Param:
/// packet_number - u64 (the unacknowledged packet)
/// largest_acked - u64 (the largest acknowledged number)
/// time_since_sent - u64 (microseconds since it was sent)
/// smoothed_rtt - u64 (microseconds)
/// latest_rtt - u64 (microseconds)
///
/// Return:
/// - bool (true when lost)
pub fn packetLost(
    packet_number: u64,
    largest_acked: u64,
    time_since_sent: u64,
    smoothed_rtt: u64,
    latest_rtt: u64,
) bool {
    if (packet_number >= largest_acked) return false;
    if (largest_acked - packet_number >= PACKET_THRESHOLD) return true;

    return time_since_sent >= lossTimeThreshold(smoothed_rtt, latest_rtt);
}

/// The Probe Timeout (RFC 9002 6.2.1): smoothed_rtt + max(4 rttvar, granularity) +
/// max_ack_delay. The Initial and Handshake spaces pass max_ack_delay 0.
///
/// Param:
/// smoothed_rtt - u64 (microseconds)
/// rttvar - u64 (microseconds)
/// max_ack_delay - u64 (microseconds)
///
/// Return:
/// - u64 (microseconds)
pub fn computePto(smoothed_rtt: u64, rttvar: u64, max_ack_delay: u64) u64 {
    return smoothed_rtt + @max(4 * rttvar, GRANULARITY_US) + max_ack_delay;
}

/// Apply the PTO backoff (RFC 9002 6.2.1): each consecutive timeout doubles it.
///
/// Param:
/// base_pto - u64 (microseconds)
/// backoff_count - u6 (consecutive timeouts)
///
/// Return:
/// - u64 (microseconds)
pub fn ptoWithBackoff(base_pto: u64, backoff_count: u6) u64 {
    return base_pto << backoff_count;
}

/// The RFC 9002 7.2 initial window: ten datagrams, capped at the larger of 14720
/// bytes and two datagrams.
///
/// Param:
/// max_datagram_size - u64 (bytes)
///
/// Return:
/// - u64 (bytes)
pub fn initialWindow(max_datagram_size: u64) u64 {
    return @min(10 * max_datagram_size, @max(2 * max_datagram_size, 14_720));
}

/// The minimum window (RFC 9002 7.2): two datagrams.
///
/// Param:
/// max_datagram_size - u64 (bytes)
///
/// Return:
/// - u64 (bytes)
pub fn minimumWindow(max_datagram_size: u64) u64 {
    return 2 * max_datagram_size;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: recovery, the RFC 9002 constants hold" {
    try std.testing.expectEqual(@as(u64, 3), PACKET_THRESHOLD);
    try std.testing.expectEqual(@as(u64, 1000), GRANULARITY_US);
    try std.testing.expectEqual(@as(u64, 3), PERSISTENT_CONGESTION_THRESHOLD);
    try std.testing.expectEqual(@as(u64, 333_000), INITIAL_RTT_US);
}

test "zix http3 quic: recovery, packetLost by the packet threshold" {
    try std.testing.expect(packetLost(7, 10, 0, 100_000, 100_000));
    try std.testing.expect(!packetLost(8, 10, 0, 100_000, 100_000));
}

test "zix http3 quic: recovery, packetLost never for the largest acked or later" {
    try std.testing.expect(!packetLost(10, 10, 999_999_999, 100_000, 100_000));
    try std.testing.expect(!packetLost(11, 10, 999_999_999, 100_000, 100_000));
}

test "zix http3 quic: recovery, packetLost by the time threshold" {
    try std.testing.expectEqual(@as(u64, 135_000), lossTimeThreshold(100_000, 120_000));
    try std.testing.expect(packetLost(9, 10, 140_000, 100_000, 120_000));
    try std.testing.expect(!packetLost(9, 10, 100_000, 100_000, 120_000));
}

test "zix http3 quic: recovery, lossTimeThreshold floors at the granularity" {
    try std.testing.expectEqual(@as(u64, 1000), lossTimeThreshold(100, 200));
}

test "zix http3 quic: recovery, computePto follows RFC 9002 6.2.1" {
    try std.testing.expectEqual(@as(u64, 283_748), computePto(100_000, 39_687, 25_000));
    try std.testing.expectEqual(@as(u64, 258_748), computePto(100_000, 39_687, 0));
    try std.testing.expectEqual(@as(u64, 51_000), computePto(50_000, 100, 0));
}

test "zix http3 quic: recovery, ptoWithBackoff doubles per timeout" {
    const base = computePto(100_000, 39_687, 25_000);

    try std.testing.expectEqual(@as(u64, 283_748), ptoWithBackoff(base, 0));
    try std.testing.expectEqual(@as(u64, 567_496), ptoWithBackoff(base, 1));
    try std.testing.expectEqual(@as(u64, 1_134_992), ptoWithBackoff(base, 2));
}

test "zix http3 quic: recovery, initialWindow follows RFC 9002 7.2" {
    try std.testing.expectEqual(@as(u64, 12_000), initialWindow(1200));
    try std.testing.expectEqual(@as(u64, 14_720), initialWindow(1472));
    try std.testing.expectEqual(@as(u64, 18_000), initialWindow(9000));
}

test "zix http3 quic: recovery, minimumWindow is two datagrams" {
    try std.testing.expectEqual(@as(u64, 2400), minimumWindow(1200));
}

test "zix http3 quic: recovery, nowUs is the http3 clock" {
    const first = nowUs();

    try std.testing.expect(first > 0);
    try std.testing.expect(nowUs() >= first);
}

