//! ZIX Http3 quic NewConnId
//!
//! ### file: src/zix/udp/http3/quic/NewConnId.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The validated fields of a NEW_CONNECTION_ID frame (RFC 9000 19.15).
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

/// The Sequence Number.
seq: u64,
/// The Retire Prior To value, at most `seq`.
retire_prior_to: u64,
/// The connection ID length, 1 to 20.
length: u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: NewConnId, keeps every field" {
    const frame: Self = .{
        .seq = 2,
        .retire_prior_to = 1,
        .length = 8,
    };

    try std.testing.expectEqual(@as(u64, 2), frame.seq);
    try std.testing.expectEqual(@as(u64, 1), frame.retire_prior_to);
    try std.testing.expectEqual(@as(u8, 8), frame.length);
}

