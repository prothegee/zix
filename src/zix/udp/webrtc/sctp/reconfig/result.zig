//! ZIX Webrtc sctp reconfig result
//!
//! ### file: src/zix/udp/webrtc/sctp/reconfig/result.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What the peer made of a request (RFC 6525 4.4 Table 3).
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
const parameter = @import("../parameter.zig");
const reconfig = @import("../reconfig.zig");

// --------------------------------------------------------- //
// Public:

/// What the peer made of a request (RFC 6525 4.4 Table 3).
pub const Result = enum(u32) {
    /// The request was valid and there was nothing that needed doing.
    SUCCESS_NOTHING_TO_DO = 0,
    SUCCESS_PERFORMED = 1,
    /// Understood and refused.
    DENIED = 2,
    ERROR_WRONG_SSN = 3,
    ERROR_REQUEST_IN_PROGRESS = 4,
    ERROR_BAD_SEQUENCE_NUMBER = 5,
    /// Accepted, and the answer comes later.
    IN_PROGRESS = 6,
    _,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: reconfig response, a plain answer carries no TSN fields" {
    var buf: [32]u8 = undefined;
    const written = try reconfig.writeResponse(&buf, .{
        .response_sequence = 1000,
        .result = .SUCCESS_PERFORMED,
    });

    try std.testing.expectEqual(@as(u16, 12), std.mem.readInt(u16, written[2..4], .big));

    const response = try reconfig.readResponse(
        parameter.find(written, .RECONFIG_RESPONSE).?.value,
    );

    try std.testing.expectEqual(@as(u32, 1000), response.response_sequence);
    try std.testing.expectEqual(Result.SUCCESS_PERFORMED, response.result);
    try std.testing.expect(response.isSuccess());
    try std.testing.expect(response.sender_next_tsn == null);
}

test "zix webrtc sctp: reconfig response, a failure result is not a success" {
    var buf: [32]u8 = undefined;

    const refusals = [_]Result{
        .DENIED,
        .ERROR_WRONG_SSN,
        .ERROR_BAD_SEQUENCE_NUMBER,
        .IN_PROGRESS,
    };
    for (refusals) |result| {
        const written = try reconfig.writeResponse(&buf, .{
            .response_sequence = 1,
            .result = result,
        });
        const response = try reconfig.readResponse(
            parameter.find(written, .RECONFIG_RESPONSE).?.value,
        );

        try std.testing.expect(!response.isSuccess());
    }
}

