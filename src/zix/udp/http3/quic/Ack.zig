//! ZIX Http3 quic Ack
//!
//! ### file: src/zix/udp/http3/quic/Ack.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A parsed ACK frame (RFC 9000 19.3): absolute ranges resolved from the relative
//! encoding, the decoded delay, and the ECN counts of type 0x03.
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
const AckRange = @import("AckRange.zig");

// --------------------------------------------------------- //
// Fields:

/// The largest acknowledged packet number.
largest: u64,
/// The ACK delay in microseconds, scaled by the peer's ack_delay_exponent.
delay_us: u64,
/// The ranges, largest first. Only the first `range_len` are set.
ranges: [16]AckRange,
/// The number of ranges set.
range_len: usize,
/// ECT0, ECT1, and ECN-CE counts, present only for type 0x03.
ecn: ?[3]u64,
/// Bytes of the input the frame occupied, so the caller can step past it.
consumed: usize,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: Ack, keeps the first range" {
    var ranges: [16]AckRange = undefined;
    ranges[0] = .{
        .smallest = 1,
        .largest = 2,
    };
    const ack: Self = .{
        .largest = 2,
        .delay_us = 0,
        .ranges = ranges,
        .range_len = 1,
        .ecn = null,
        .consumed = 5,
    };

    try std.testing.expectEqual(@as(u64, 1), ack.ranges[0].smallest);
    try std.testing.expect(ack.ecn == null);
}

