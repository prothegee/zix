//! ZIX Webrtc sctp send queue
//!
//! ### file: src/zix/udp/webrtc/sctp/send_queue.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! SCTP send-side bookkeeping (RFC 9260 6.1, 6.3.3, 7.2.4, and RFC 3758 3.5).
//!
//! ### note:
//!
//! - TSNs are assigned here, one per chunk, in the order chunks are queued. Stream sequence
//!   numbers are not: they are per stream and belong to whatever owns the streams.
//! - Round trip samples come only from chunks that were never retransmitted. That is Karn's
//!   algorithm (RFC 9260 6.3.1 C5), and without it a retransmission acknowledged quickly looks
//!   like a fast path and drives the timeout down until nothing ever completes.
//! - A chunk acknowledged only by a gap block is marked but NOT dropped. A receiver is allowed
//!   to renege on gap blocks, and only the cumulative point is a promise. Chunks are freed when
//!   the cumulative point passes them.
//! - Missing reports are counted against the highest TSN newly acknowledged, not against
//!   everything unacknowledged (RFC 9260 7.2.4). A chunk above that point has not been passed
//!   over, it simply has not been reached.
//! - Abandonment is what partial reliability means on this side: a chunk past its retransmit
//!   count or its deadline is dropped and the receiver is told to skip it with a FORWARD TSN.
//!   Nothing here sends that chunk, it only says where the point would move to.
//! - This needs an allocator that reclaims. Chunks are freed as they are acknowledged.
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
// Public:

/// How many gap reports a chunk survives before it is retransmitted (RFC 9260 7.2.4).
pub const FAST_RETRANSMIT_THRESHOLD: u8 = 3;

/// Ceilings on how much unacknowledged data is held.
pub const Limits = @import("send_queue/Limits.zig");

/// How hard the sender tries before giving up on a chunk (RFC 3758 3.5).
pub const Reliability = @import("send_queue/Reliability.zig");

/// What the caller hands in to be sent.
pub const Outgoing = @import("send_queue/Outgoing.zig");

/// One chunk being tracked.
pub const Outstanding = @import("send_queue/Outstanding.zig");

/// What one SACK changed.
pub const SackOutcome = @import("send_queue/SackOutcome.zig");

/// Holds unacknowledged chunks and decides what happens to them.
pub const SendQueue = @import("send_queue/SendQueue.zig");

/// Where a chunk is in its life.
pub const State = @import("send_queue/state.zig").State;

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: send queue, FAST_RETRANSMIT_THRESHOLD is 3 gap reports" {
    try std.testing.expectEqual(@as(u8, 3), FAST_RETRANSMIT_THRESHOLD);
}

test "zix webrtc sctp: send queue, a new queue holds nothing" {
    var queue = SendQueue.init(std.testing.allocator, .{}, 100);
    defer queue.deinit();

    try std.testing.expectEqual(@as(usize, 0), queue.count());
}

