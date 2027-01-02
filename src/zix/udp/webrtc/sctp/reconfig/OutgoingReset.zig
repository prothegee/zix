//! ZIX Webrtc sctp reconfig OutgoingReset
//!
//! ### file: src/zix/udp/webrtc/sctp/reconfig/OutgoingReset.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A request to reset this sender's own outgoing streams (RFC 6525 4.1).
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
const reconfig = @import("../reconfig.zig");

// --------------------------------------------------------- //
// Fields:

request_sequence: u32,
/// The incoming request this answers, or the last one seen minus one.
response_sequence: u32,
/// The last TSN the sender assigned. The reset waits for everything up to it.
last_assigned_tsn: u32,
/// The stream number list, still packed. Empty means every stream.
streams: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// How many streams are named. Zero means all of them.
///
/// Return:
/// - usize
pub fn streamCount(self: Self) usize {
    return self.streams.len / reconfig.STREAM_LEN;
}

/// One stream number by position.
///
/// Param:
/// index - usize
///
/// Return:
/// - ?u16
pub fn stream(self: Self, index: usize) ?u16 {
    return reconfig.readStream(self.streams, index);
}

/// Whether a given stream is covered, list or no list.
///
/// Param:
/// stream_identifier - u16
///
/// Return:
/// - bool
pub fn covers(self: Self, stream_identifier: u16) bool {
    return reconfig.listCovers(self.streams, stream_identifier);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testReset(streams: []const u8) Self {
    return .{
        .request_sequence = 1,
        .response_sequence = 0,
        .last_assigned_tsn = 9,
        .streams = streams,
    };
}

test "zix webrtc sctp: OutgoingReset, names the listed streams" {
    const request = testReset(&.{ 0, 1, 0, 3 });

    try std.testing.expectEqual(@as(usize, 2), request.streamCount());
    try std.testing.expectEqual(@as(?u16, 3), request.stream(1));
    try std.testing.expect(request.covers(1));
    try std.testing.expect(!request.covers(2));
}

test "zix webrtc sctp: OutgoingReset, an empty list covers every stream" {
    const request = testReset("");

    try std.testing.expectEqual(@as(usize, 0), request.streamCount());
    try std.testing.expect(request.stream(0) == null);
    try std.testing.expect(request.covers(65535));
}

