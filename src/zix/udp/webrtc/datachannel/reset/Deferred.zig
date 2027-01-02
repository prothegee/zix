//! ZIX Webrtc datachannel reset Deferred
//!
//! ### file: src/zix/udp/webrtc/datachannel/reset/Deferred.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A request held until the data in front of it arrives (RFC 6525 5.2.2 E2).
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
const reset = @import("../reset.zig");

// --------------------------------------------------------- //
// Fields:

request_sequence: u32,
last_assigned_tsn: u32,
/// Copied, because the request does not outlive the datagram it came in.
streams: [reset.MAX_DEFERRED_STREAMS]u16,
count: usize,
all: bool,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc datachannel: Deferred, names up to MAX_DEFERRED_STREAMS streams" {
    const deferred: Self = .{
        .request_sequence = 1,
        .last_assigned_tsn = 10,
        .streams = @splat(7),
        .count = reset.MAX_DEFERRED_STREAMS,
        .all = false,
    };

    try std.testing.expectEqual(deferred.streams.len, deferred.count);
}

test "zix webrtc datachannel: Deferred, every stream is asked for with no name" {
    const deferred: Self = .{
        .request_sequence = 1,
        .last_assigned_tsn = 10,
        .streams = undefined,
        .count = 0,
        .all = true,
    };

    try std.testing.expect(deferred.all);
    try std.testing.expectEqual(@as(usize, 0), deferred.count);
}

