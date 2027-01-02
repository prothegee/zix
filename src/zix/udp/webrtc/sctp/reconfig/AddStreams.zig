//! ZIX Webrtc sctp reconfig AddStreams
//!
//! ### file: src/zix/udp/webrtc/sctp/reconfig/AddStreams.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A request to widen the association (RFC 6525 4.5, 4.6).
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
/// How many streams to add. Which direction depends on the parameter type it came in.
count: u16,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: AddStreams, keeps the request and the count" {
    const add: Self = .{
        .request_sequence = 3,
        .count = 16,
    };

    try std.testing.expectEqual(@as(u32, 3), add.request_sequence);
    try std.testing.expectEqual(@as(u16, 16), add.count);
}

test "zix webrtc sctp: AddStreams, a count of 65535 is kept" {
    const add: Self = .{
        .request_sequence = 0,
        .count = std.math.maxInt(u16),
    };

    try std.testing.expectEqual(@as(u16, 65535), add.count);
}

