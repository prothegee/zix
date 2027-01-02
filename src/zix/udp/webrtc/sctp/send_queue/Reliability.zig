//! ZIX Webrtc sctp send queue Reliability
//!
//! ### file: src/zix/udp/webrtc/sctp/send_queue/Reliability.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! How hard the sender tries before giving up on a chunk (RFC 3758 3.5).
//!
//! ### note:
//!
//! - Both null is a fully reliable chunk, which is what a reliable data channel uses.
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
const SendQueue = @import("SendQueue.zig");
const forward_tsn = @import("../forward_tsn.zig");

// --------------------------------------------------------- //
// Fields:

/// Give up after this many retransmissions.
max_retransmits: ?u16 = null,
/// Give up once this point on the caller's clock has passed.
expires_ms: ?u64 = null,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testQueue() SendQueue {
    return SendQueue.init(std.testing.allocator, .{}, 100);
}

test "zix webrtc sctp: send queue forward, the list carries the highest skipped" {
    var queue = testQueue();
    defer queue.deinit();

    const lossy: Self = .{ .expires_ms = 2_000 };

    _ = try queue.append(.{
        .stream_identifier = 1,
        .stream_sequence = 4,
        .payload = "a",
        .reliability = lossy,
    }, 0);
    _ = try queue.append(.{
        .stream_identifier = 1,
        .stream_sequence = 5,
        .payload = "b",
        .reliability = lossy,
    }, 0);
    _ = try queue.append(.{
        .stream_identifier = 2,
        .stream_sequence = 9,
        .payload = "c",
        .reliability = lossy,
    }, 0);

    for (100..103) |tsn| queue.markSent(@intCast(tsn), 1_000);
    _ = queue.abandonExpired(2_000);

    const point = queue.forwardTsnPoint().?;

    var entries: [4]forward_tsn.StreamEntry = undefined;
    const listed = queue.forwardTsnStreams(point, &entries);

    try std.testing.expectEqual(@as(usize, 2), listed.len);
    try std.testing.expectEqual(@as(u16, 1), listed[0].stream_identifier);
    try std.testing.expectEqual(@as(u16, 5), listed[0].stream_sequence);
    try std.testing.expectEqual(@as(u16, 2), listed[1].stream_identifier);
    try std.testing.expectEqual(@as(u16, 9), listed[1].stream_sequence);
}

