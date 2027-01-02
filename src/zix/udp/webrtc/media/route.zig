//! ZIX Webrtc media route
//!
//! ### file: src/zix/udp/webrtc/media/route.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Media routes into one receiver (RFC 3550 5.1, RFC 7667 3.7).
//!
//! ### note:
//!
//! - A forwarder cannot pass a source's numbering along untouched forever. The moment one output
//!   stream is fed by a different source, the sequence numbers and the timestamps jump, and the
//!   receiver reads a jump as loss. The offsets in forward.Mapping are what hides that, and this
//!   table is where they are kept.
//! - The default route is the source's own identifier with no offsets, which is what a broadcast
//!   of one sender needs and is the honest thing to start from: nothing has been renumbered yet.
//! - What was last sent is tracked per route, because a source switch is computed from it and a
//!   retransmission request is answered against it. Neither is answerable from the mapping
//!   alone.
//! - Bounded and allocation-free, the same as the stream set beside it.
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

/// How many sources may feed one receiver.
pub const MAX_ROUTES: usize = 8;

/// One source, as one receiver sees it.
pub const Route = @import("route/Route.zig");

/// Every source feeding one receiver.
pub const Table = @import("route/Table.zig");

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const stream_set = @import("stream_set.zig");

test "zix webrtc media: route, one receiver has a session for every route" {
    try std.testing.expect(MAX_ROUTES <= stream_set.MAX_STREAMS);
}

test "zix webrtc media: route, a room has more than one source" {
    try std.testing.expect(MAX_ROUTES > 1);
}

