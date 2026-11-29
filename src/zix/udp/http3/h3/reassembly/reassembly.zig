//! ZIX Http3 h3 reassembly
//!
//! ### file: src/zix/udp/http3/h3/reassembly/reassembly.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Request stream reassembly: holds a request the client has not finished sending,
//! so the handler runs once, with the whole body.
//!
//! ### note:
//!
//! The pool belongs to the worker, not to a connection: a worker holds 256
//! connections, a per-connection buffer would be paid 256 times.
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

/// The outcome of one fed frame.
pub const Feed = @import("feed.zig").Feed;

/// One request stream being assembled.
pub const PendingStream = @import("PendingStream.zig");

/// The worker's pool of streams being assembled.
pub const Pool = @import("Pool.zig");

/// Default streams one worker assembles at once (max_pending_request_streams).
pub const DEFAULT_PENDING_STREAMS: usize = 16;

/// Default bytes one stream holds, HEADERS plus body (max_request_stream_bytes).
pub const DEFAULT_STREAM_BYTES: usize = 8192;

/// The smallest configurable stream size. Below it a HEADERS frame can overflow.
pub const MIN_STREAM_BYTES: usize = 1024;

/// Microseconds without a frame before a slot may be taken for another stream.
pub const STALE_US: u64 = 2_000_000;

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 h3 reassembly: reassembly, the default size is above the minimum" {
    try std.testing.expect(DEFAULT_STREAM_BYTES >= MIN_STREAM_BYTES);
}

test "zix http3 h3 reassembly: reassembly, a stale slot waits two seconds" {
    try std.testing.expectEqual(@as(u64, 2_000_000), STALE_US);
}

