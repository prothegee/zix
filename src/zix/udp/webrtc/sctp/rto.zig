//! ZIX Webrtc sctp rto
//!
//! ### file: src/zix/udp/webrtc/sctp/rto.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! SCTP retransmission timeout (RFC 9260 6.3.1).
//!
//! ### note:
//!
//! - Milliseconds throughout, and the clock is the caller's. Nothing here reads a timer.
//! - The floor matters more than it looks. RFC 9260 16 puts RTO.Min at one second, and a shorter
//!   floor makes an association fire spurious timeouts on an otherwise healthy path. It is a
//!   setting rather than a constant only because a test needs to move faster than a second.
//! - Karn's algorithm is not enforced here: this file cannot tell whether the chunk that
//!   produced a measurement was retransmitted. The caller must simply not offer a measurement
//!   taken from a retransmitted chunk, because the answer is ambiguous.
//! - Integer arithmetic throughout. The alpha and beta of the RFC are 1/8 and 1/4, which are
//!   shifts, so nothing here needs floating point.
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
// Public:

/// The protocol parameters RFC 9260 16 recommends, in milliseconds.
pub const Config = @import("rto/Config.zig");

/// Tracks the round trip and the timeout derived from it.
pub const Estimator = @import("rto/Estimator.zig");

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: rto, a new estimator waits the initial timeout" {
    const estimator = Estimator.init(.{ .initial_ms = 3_000 });

    try std.testing.expectEqual(@as(u64, 3_000), estimator.timeout_ms);
}

test "zix webrtc sctp: rto, backing off stops at the largest timeout" {
    var estimator = Estimator.init(.{});
    for (0..20) |_| estimator.backOff();

    try std.testing.expectEqual(@as(u64, 60_000), estimator.timeout_ms);
}

