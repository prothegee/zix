//! ZIX Http3 quic AckRange
//!
//! ### file: src/zix/udp/http3/quic/AckRange.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One contiguous acknowledged packet number range, inclusive (RFC 9000 19.3.1).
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

/// The smallest acknowledged packet number.
smallest: u64,
/// The largest acknowledged packet number.
largest: u64,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: AckRange, keeps both bounds" {
    const range: Self = .{
        .smallest = 7,
        .largest = 10,
    };

    try std.testing.expectEqual(@as(u64, 7), range.smallest);
    try std.testing.expectEqual(@as(u64, 10), range.largest);
}

