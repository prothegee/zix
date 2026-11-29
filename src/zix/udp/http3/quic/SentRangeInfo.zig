//! ZIX Http3 quic SentRangeInfo
//!
//! ### file: src/zix/udp/http3/quic/SentRangeInfo.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The stream byte range one sent 1-RTT packet carried, what a loss resends
//! (RFC 9002 6.1).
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

/// The stream the range belongs to.
stream_id: u64,
/// Where the range starts in the stream.
offset: usize,
/// Range length in bytes.
length: u32,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: SentRangeInfo, keeps every field" {
    const info: Self = .{
        .stream_id = 4,
        .offset = 1200,
        .length = 100,
    };

    try std.testing.expectEqual(@as(u64, 4), info.stream_id);
    try std.testing.expectEqual(@as(usize, 1200), info.offset);
    try std.testing.expectEqual(@as(u32, 100), info.length);
}

