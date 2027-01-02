//! ZIX Webrtc sctp send queue Limits
//!
//! ### file: src/zix/udp/webrtc/sctp/send_queue/Limits.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Ceilings on how much unacknowledged data is held.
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

max_outstanding_chunks: usize = 512,
max_outstanding_bytes: usize = 1024 * 1024,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: send queue Limits, a full chunk count fits the byte ceiling" {
    const limits: Self = .{};

    try std.testing.expect(limits.max_outstanding_chunks * 1200 <= limits.max_outstanding_bytes);
}

test "zix webrtc sctp: send queue Limits, a zero ceiling is kept" {
    const limits: Self = .{ .max_outstanding_bytes = 0 };

    try std.testing.expectEqual(@as(usize, 0), limits.max_outstanding_bytes);
}

