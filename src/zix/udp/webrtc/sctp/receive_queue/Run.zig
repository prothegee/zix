//! ZIX Webrtc sctp receive queue Run
//!
//! ### file: src/zix/udp/webrtc/sctp/receive_queue/Run.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A run of TSNs received with nothing missing inside it.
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

first: u32,
last: u32,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: Run, one tsn is a run" {
    const run: Self = .{
        .first = 5,
        .last = 5,
    };

    try std.testing.expectEqual(run.first, run.last);
}

test "zix webrtc sctp: Run, a run may cross the tsn wrap" {
    const run: Self = .{
        .first = std.math.maxInt(u32),
        .last = 1,
    };

    try std.testing.expectEqual(@as(u32, 2), run.last -% run.first);
}

