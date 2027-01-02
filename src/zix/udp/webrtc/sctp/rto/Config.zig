//! ZIX Webrtc sctp rto Config
//!
//! ### file: src/zix/udp/webrtc/sctp/rto/Config.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The protocol parameters RFC 9260 16 recommends, in milliseconds.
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

/// RTO.Initial, used until a round trip has actually been measured.
initial_ms: u64 = 1_000,
/// RTO.Min, the floor every computed value is raised to.
min_ms: u64 = 1_000,
/// RTO.Max, the ceiling that caps the doubling.
max_ms: u64 = 60_000,
/// RTO.Alpha as a right shift, so 3 means one eighth.
alpha_shift: u3 = 3,
/// RTO.Beta as a right shift, so 2 means one quarter.
beta_shift: u3 = 2,
/// Clock granularity, the value RTTVAR is raised to when it computes as zero.
granularity_ms: u64 = 1,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: rto Config, defaults are the RFC 9260 values" {
    const config: Self = .{};

    try std.testing.expectEqual(@as(u64, 1_000), config.initial_ms);
    try std.testing.expectEqual(@as(u64, 1_000), config.min_ms);
    try std.testing.expectEqual(@as(u64, 60_000), config.max_ms);
}

test "zix webrtc sctp: rto Config, the initial value sits inside the limits" {
    const config: Self = .{};

    try std.testing.expect(
        config.initial_ms >= config.min_ms and config.initial_ms <= config.max_ms,
    );
    try std.testing.expect(config.granularity_ms > 0);
}

