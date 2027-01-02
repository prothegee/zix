//! ZIX Webrtc sctp reassembly Limits
//!
//! ### file: src/zix/udp/webrtc/sctp/reassembly/Limits.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Ceilings that keep one peer from making this endpoint hold memory forever.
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

// --------------------------------------------------------- //
// Fields:

/// Largest message that will be reassembled, in bytes.
max_message_bytes: usize = 256 * 1024,
/// Largest total payload held for chunks waiting on a hole.
max_pending_bytes: usize = 256 * 1024,
/// Largest number of chunks held waiting on a hole.
max_pending_chunks: usize = 512,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: reassembly Limits, a held message fits the pending bytes" {
    const limits: Self = .{};

    try std.testing.expect(limits.max_pending_bytes >= limits.max_message_bytes);
}

test "zix webrtc sctp: reassembly Limits, a zero chunk ceiling is kept" {
    const limits: Self = .{ .max_pending_chunks = 0 };

    try std.testing.expectEqual(@as(usize, 0), limits.max_pending_chunks);
}

