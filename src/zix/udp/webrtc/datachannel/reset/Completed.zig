//! ZIX Webrtc datachannel reset Completed
//!
//! ### file: src/zix/udp/webrtc/datachannel/reset/Completed.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The answer to a request this endpoint sent.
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
/// The stream the request named.
stream_identifier: u16,
result: reconfig.Result,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Whether the peer performed the reset, or found nothing that needed doing.
///
/// Return:
/// - bool
pub fn isSuccess(self: Self) bool {
    return switch (self.result) {
        .SUCCESS_NOTHING_TO_DO, .SUCCESS_PERFORMED => true,
        else => false,
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testCompleted(result: reconfig.Result) Self {
    return .{
        .request_sequence = 1,
        .stream_identifier = 2,
        .result = result,
    };
}

test "zix webrtc datachannel: Completed, a performed reset is a success" {
    try std.testing.expect(testCompleted(.SUCCESS_PERFORMED).isSuccess());
    try std.testing.expect(testCompleted(.SUCCESS_NOTHING_TO_DO).isSuccess());
}

test "zix webrtc datachannel: Completed, denied and in progress are not a success" {
    try std.testing.expect(!testCompleted(.DENIED).isSuccess());
    try std.testing.expect(!testCompleted(.IN_PROGRESS).isSuccess());
}

