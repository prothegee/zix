//! ZIX Http3 h3 reassembly feed
//!
//! ### file: src/zix/udp/http3/h3/reassembly/feed.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What one fed STREAM frame means for the request stream it belongs to.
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
const PendingStream = @import("PendingStream.zig");

// --------------------------------------------------------- //
// Public:

/// The outcome of `Pool.feed`.
pub const Feed = union(enum) {
    /// The stream ended and its bytes are contiguous: decode, serve, release.
    ready: *PendingStream,
    /// More bytes are expected. Carries the slot, so the caller can keep the
    /// client's stream credit ahead.
    waiting: *PendingStream,
    /// No slot could be opened, nothing is held. The caller answers 503.
    refused,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 h3 reassembly: feed, refused carries no slot" {
    const outcome: Feed = .refused;

    try std.testing.expect(outcome == .refused);
}

test "zix http3 h3 reassembly: feed, has the three outcomes" {
    try std.testing.expectEqual(@as(usize, 3), @typeInfo(Feed).@"union".field_names.len);
}

