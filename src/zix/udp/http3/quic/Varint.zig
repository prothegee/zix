//! ZIX Http3 quic Varint
//!
//! ### file: src/zix/udp/http3/quic/Varint.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One decoded QUIC variable-length integer (RFC 9000 16): the value and the number
//! of bytes it took on the wire.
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

/// The decoded value, at most 2^62 - 1.
value: u64,
/// Bytes the integer occupied: 1, 2, 4, or 8.
len: usize,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: Varint, keeps the value and the length" {
    const varint: Self = .{
        .value = 37,
        .len = 2,
    };

    try std.testing.expectEqual(@as(u64, 37), varint.value);
    try std.testing.expectEqual(@as(usize, 2), varint.len);
}

