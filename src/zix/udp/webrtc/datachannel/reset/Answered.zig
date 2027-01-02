//! ZIX Webrtc datachannel reset Answered
//!
//! ### file: src/zix/udp/webrtc/datachannel/reset/Answered.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The last request answered, so a retransmission of it gets the same answer.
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
const reconfig = @import("../../sctp/reconfig.zig");

// --------------------------------------------------------- //
// Fields:

request_sequence: u32,
result: reconfig.Result,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc datachannel: Answered, keeps the sequence and the result together" {
    const answered: Self = .{
        .request_sequence = 9,
        .result = .DENIED,
    };

    try std.testing.expectEqual(@as(u32, 9), answered.request_sequence);
    try std.testing.expectEqual(reconfig.Result.DENIED, answered.result);
}

test "zix webrtc datachannel: Answered, the sequence at the wrap is kept" {
    const answered: Self = .{
        .request_sequence = std.math.maxInt(u32),
        .result = .SUCCESS_PERFORMED,
    };

    try std.testing.expectEqual(@as(u32, 0xFFFF_FFFF), answered.request_sequence);
}

