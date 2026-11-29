//! ZIX Http3 h3 qpack IntResult
//!
//! ### file: src/zix/udp/http3/h3/qpack/IntResult.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One decoded prefixed integer (RFC 7541 5.1): the value and the bytes it took.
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

/// The decoded value.
value: u64,
/// Bytes the integer occupied.
len: usize,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 h3 qpack: IntResult, keeps the value and the length" {
    const int: Self = .{
        .value = 1337,
        .len = 3,
    };

    try std.testing.expectEqual(@as(u64, 1337), int.value);
    try std.testing.expectEqual(@as(usize, 3), int.len);
}

