//! ZIX Webrtc datachannel reset Handled
//!
//! ### file: src/zix/udp/webrtc/datachannel/reset/Handled.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What one arriving RE-CONFIG chunk turned out to be.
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
const Completed = @import("Completed.zig");
const reconfig = @import("../../sctp/reconfig.zig");

// --------------------------------------------------------- //
// Fields:

/// The peer reset these outgoing streams of its own, so nothing more arrives on them.
/// Borrowed from the chunk value. Absent when the request was held or refused.
peer_reset: ?reconfig.OutgoingReset = null,
/// The peer answered a request from here.
completed: ?Completed = null,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc datachannel: Handled, the default did nothing" {
    const handled: Self = .{};

    try std.testing.expect(handled.peer_reset == null);
    try std.testing.expect(handled.completed == null);
}

test "zix webrtc datachannel: Handled, one chunk may carry a request and an answer" {
    const handled: Self = .{
        .peer_reset = .{
            .request_sequence = 1,
            .response_sequence = 0,
            .last_assigned_tsn = 5,
            .streams = "",
        },
        .completed = .{
            .request_sequence = 2,
            .stream_identifier = 4,
            .result = .SUCCESS_PERFORMED,
        },
    };

    try std.testing.expect(handled.peer_reset.?.covers(4));
    try std.testing.expect(handled.completed.?.isSuccess());
}

