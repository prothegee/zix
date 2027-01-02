//! ZIX Webrtc sctp reconfig Response
//!
//! ### file: src/zix/udp/webrtc/sctp/reconfig/Response.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The answer to any request (RFC 6525 4.4).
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
const Result = @import("result.zig").Result;

// --------------------------------------------------------- //
// Fields:

response_sequence: u32,
result: Result,
/// Only carried when answering a full SSN and TSN reset.
sender_next_tsn: ?u32 = null,
/// Only carried when answering a full SSN and TSN reset.
receiver_next_tsn: ?u32 = null,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Whether the request was accepted, whether or not it needed doing.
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

fn testResponse(result: Result) Self {
    return .{
        .response_sequence = 1,
        .result = result,
    };
}

test "zix webrtc sctp: reconfig Response, a performed request is a success" {
    try std.testing.expect(testResponse(.SUCCESS_PERFORMED).isSuccess());
    try std.testing.expect(testResponse(.SUCCESS_NOTHING_TO_DO).isSuccess());
}

test "zix webrtc sctp: reconfig Response, a refusal is not a success" {
    try std.testing.expect(!testResponse(.DENIED).isSuccess());
    try std.testing.expect(!testResponse(.ERROR_WRONG_SSN).isSuccess());
}

test "zix webrtc sctp: reconfig Response, a stream reset carries no tsn" {
    try std.testing.expect(testResponse(.DENIED).sender_next_tsn == null);
    try std.testing.expect(testResponse(.DENIED).receiver_next_tsn == null);
}

