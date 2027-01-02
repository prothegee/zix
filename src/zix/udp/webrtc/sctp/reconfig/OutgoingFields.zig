//! ZIX Webrtc sctp reconfig OutgoingFields
//!
//! ### file: src/zix/udp/webrtc/sctp/reconfig/OutgoingFields.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The three numbers an outgoing reset request carries, without its stream list.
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

request_sequence: u32,
/// The incoming request this answers, or the last one seen minus one.
response_sequence: u32,
/// The last TSN this sender assigned.
last_assigned_tsn: u32,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: OutgoingFields, keeps the three sequence numbers apart" {
    const fields: Self = .{
        .request_sequence = 1,
        .response_sequence = 2,
        .last_assigned_tsn = 3,
    };

    try std.testing.expect(fields.request_sequence < fields.response_sequence);
    try std.testing.expect(fields.response_sequence < fields.last_assigned_tsn);
}

test "zix webrtc sctp: OutgoingFields, the response before request 0 wraps" {
    const fields: Self = .{
        .request_sequence = 0,
        .response_sequence = @as(u32, 0) -% 1,
        .last_assigned_tsn = 0,
    };

    try std.testing.expectEqual(@as(u32, 0xFFFF_FFFF), fields.response_sequence);
}

