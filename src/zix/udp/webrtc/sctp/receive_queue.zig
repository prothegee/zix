//! ZIX Webrtc sctp receive queue
//!
//! ### file: src/zix/udp/webrtc/sctp/receive_queue.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! SCTP receive-side TSN bookkeeping (RFC 9260 6.2, 6.7).
//!
//! ### note:
//!
//! - This tracks TSN numbers only, never payload. What happens to the bytes is reassembly's job,
//!   and the two advance together because both only move on contiguous arrivals.
//! - Runs are kept merged and isolated: a TSN that touches a run extends it, and a TSN that
//!   joins two runs collapses them into one. That is what RFC 9260 3.3.4 means by gap blocks
//!   being isolated, and it also keeps the count small enough for a fixed array.
//! - A TSN that will not fit the run table is REFUSED rather than silently forgotten. Recording
//!   a TSN that cannot be reported would acknowledge data the peer then never resends.
//! - The duplicate list counts arrivals, not distinct TSNs, and resets every time a SACK goes
//!   out (RFC 9260 3.3.4). It is advisory, so an overflowing list drops entries rather than
//!   refusing the TSN.
//! - No allocation. The table sizes are fixed because a peer controls how fragmented the
//!   sequence gets, and a table that grew on demand would be the thing under attack.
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
const sack = @import("sack.zig");

// --------------------------------------------------------- //
// Public:

/// How many isolated runs can be tracked above the cumulative point.
pub const MAX_GAP_BLOCKS: usize = 32;

/// How many duplicate arrivals are reported in one SACK.
pub const MAX_DUPLICATES: usize = 16;

/// Largest chunk value a SACK from this queue can need.
pub const MAX_SACK_VALUE_LEN: usize = sack.FIXED_LEN +
    MAX_GAP_BLOCKS * sack.GAP_BLOCK_LEN +
    MAX_DUPLICATES * sack.DUPLICATE_LEN;

/// A run of TSNs received with nothing missing inside it.
pub const Run = @import("receive_queue/Run.zig");

/// Tracks what has arrived, and builds the SACK that says so.
pub const ReceiveQueue = @import("receive_queue/ReceiveQueue.zig");

/// What recording a TSN did.
pub const Outcome = @import("receive_queue/outcome.zig").Outcome;

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: receive queue, MAX_SACK_VALUE_LEN fits the WebRTC path" {
    try std.testing.expect(MAX_SACK_VALUE_LEN < 1200);
}

test "zix webrtc sctp: receive queue, a full sack is the fixed part and both lists" {
    try std.testing.expectEqual(@as(usize, 12 + 32 * 4 + 16 * 4), MAX_SACK_VALUE_LEN);
}

