//! ZIX Webrtc sctp send queue state
//!
//! ### file: src/zix/udp/webrtc/sctp/send_queue/state.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Where a chunk is in its life.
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
const SendQueue = @import("SendQueue.zig");
const sack = @import("../sack.zig");

// --------------------------------------------------------- //
// Public:

/// Where a chunk is in its life.
pub const State = enum {
    /// Queued, waiting for room in the congestion window.
    QUEUED,
    /// Sent and not yet acknowledged.
    IN_FLIGHT,
    /// Acknowledged, kept until the cumulative point passes it.
    ACKED,
    /// Given up on, and to be skipped with a FORWARD TSN.
    ABANDONED,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testQueue() SendQueue {
    return SendQueue.init(std.testing.allocator, .{}, 100);
}

fn sackOf(buf: []u8, cumulative: u32, blocks: []const sack.GapAckBlock) !sack.Sack {
    return sack.read(try sack.write(buf, .{
        .cumulative_tsn_ack = cumulative,
        .advertised_rwnd = 65536,
        .gap_blocks = blocks,
    }));
}

test "zix webrtc sctp: send queue sack, a chunk acknowledged only by a gap block is kept" {
    var queue = testQueue();
    defer queue.deinit();

    _ = try queue.append(.{
        .stream_identifier = 0,
        .payload = "a",
    }, 0);
    _ = try queue.append(.{
        .stream_identifier = 0,
        .payload = "b",
    }, 0);
    queue.markSent(100, 1_000);
    queue.markSent(101, 1_000);

    var buf: [64]u8 = undefined;

    // 100 is missing, 101 arrived, so the cumulative point stays below both.
    const outcome = queue.onSack(try sackOf(&buf, 99, &.{.{
        .start = 2,
        .end = 2,
    }}), 1_050);

    try std.testing.expect(!outcome.advanced);
    try std.testing.expect(!outcome.all_acked);

    // A receiver may renege on a gap block, so the chunk stays until the cumulative point moves.
    try std.testing.expectEqual(@as(usize, 2), queue.count());
    try std.testing.expectEqual(State.ACKED, queue.chunks.items[1].state);
    try std.testing.expectEqual(State.IN_FLIGHT, queue.chunks.items[0].state);
}

test "zix webrtc sctp: send queue abandon, a chunk past its retransmit limit is given up on" {
    var queue = testQueue();
    defer queue.deinit();

    _ = try queue.append(.{
        .stream_identifier = 0,
        .payload = "lossy",
        .reliability = .{ .max_retransmits = 1 },
    }, 0);

    queue.markSent(100, 1_000);
    queue.onTimeout(2_000);

    try std.testing.expect(!queue.abandonExpired(2_000));

    queue.markSent(100, 2_000);
    queue.onTimeout(3_000);

    try std.testing.expect(queue.abandonExpired(3_000));
    try std.testing.expectEqual(State.ABANDONED, queue.chunks.items[0].state);
}

