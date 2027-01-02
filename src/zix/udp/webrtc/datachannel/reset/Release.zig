//! ZIX Webrtc datachannel reset Release
//!
//! ### file: src/zix/udp/webrtc/datachannel/reset/Release.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A held request that has now been performed.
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

streams: [reset.MAX_DEFERRED_STREAMS]u16,
/// How many of `streams` are filled.
count: usize,
/// The request named no streams, which means every one of them.
all: bool,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc datachannel: Release, only the first count streams are named" {
    var release: Self = .{
        .streams = @splat(0),
        .count = 1,
        .all = false,
    };
    release.streams[0] = 6;

    try std.testing.expectEqual(@as(u16, 6), release.streams[0..release.count][0]);
}

test "zix webrtc datachannel: Release, has the room of a held request" {
    const release: Self = .{
        .streams = undefined,
        .count = 0,
        .all = true,
    };

    try std.testing.expectEqual(reset.MAX_DEFERRED_STREAMS, release.streams.len);
}

