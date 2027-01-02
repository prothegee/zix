//! ZIX Webrtc sctp congestion Config
//!
//! ### file: src/zix/udp/webrtc/sctp/congestion/Config.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Setup for one association's window.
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

/// Largest SCTP packet that fits the path, in bytes. RFC 9260 calls this PMDCS.
path_max_bytes: usize = 1200,
/// Starting slow-start threshold. RFC 9260 7.2.1 wants it arbitrarily high, so the default
/// is high enough that the window is never in congestion avoidance before any loss.
initial_ssthresh: usize = std.math.maxInt(u32),

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: congestion Config, slow start lasts until the first loss" {
    const config: Self = .{};

    try std.testing.expect(config.initial_ssthresh > 1024 * config.path_max_bytes);
}

test "zix webrtc sctp: congestion Config, the packet fits the WebRTC path minimum" {
    const config: Self = .{};

    try std.testing.expect(config.path_max_bytes <= 1200);
}

