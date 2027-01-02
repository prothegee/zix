//! ZIX Webrtc sctp congestion phase
//!
//! ### file: src/zix/udp/webrtc/sctp/congestion/phase.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Which growth rule is in force.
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
// Public:

/// Which growth rule is in force.
pub const Phase = enum {
    /// The window doubles roughly every round trip.
    SLOW_START,
    /// The window grows by one packet every round trip.
    CONGESTION_AVOIDANCE,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: Phase, members keep their order" {
    try std.testing.expect(
        @backingInt(Phase.SLOW_START) < @backingInt(Phase.CONGESTION_AVOIDANCE),
    );
}

test "zix webrtc sctp: Phase, an unknown name has no member" {
    try std.testing.expect(std.meta.stringToEnum(Phase, "SLOW_START") == .SLOW_START);
    try std.testing.expect(std.meta.stringToEnum(Phase, "slow_start") == null);
}

