//! ZIX Webrtc sctp send queue SackOutcome
//!
//! ### file: src/zix/udp/webrtc/sctp/send_queue/SackOutcome.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What one SACK changed.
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

/// Bytes acknowledged for the first time, wire cost included.
newly_acked_bytes: usize = 0,
/// Bytes outstanding just before this SACK, which the congestion window needs.
flight_before: usize = 0,
/// Whether the cumulative point moved forward.
advanced: bool = false,
/// A round trip, when one could be taken without breaking Karn's algorithm.
rtt_sample_ms: ?u64 = null,
/// Whether any chunk reached the missing report threshold and is now queued again.
fast_retransmit: bool = false,
/// Whether nothing is left outstanding.
all_acked: bool = false,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: SackOutcome, the default changed nothing" {
    const outcome: Self = .{};

    try std.testing.expectEqual(@as(usize, 0), outcome.newly_acked_bytes);
    try std.testing.expect(!outcome.advanced);
    try std.testing.expect(!outcome.fast_retransmit);
    try std.testing.expect(!outcome.all_acked);
}

test "zix webrtc sctp: SackOutcome, a round trip of 0 is still a sample" {
    const outcome: Self = .{ .rtt_sample_ms = 0 };

    try std.testing.expect(outcome.rtt_sample_ms != null);
}

