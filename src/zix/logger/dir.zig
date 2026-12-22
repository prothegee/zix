//! ZIX Logger direction
//!
//! ### file: src/zix/logger/dir.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Transfer direction for the logger `packet` and `frame` records: received
//! or sent.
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
// Public:

/// Transfer direction for packet() and frame() log calls.
pub const Dir = enum(u8) {
    /// Data came in.
    RECV = 0,
    /// Data went out.
    SEND = 1,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix logger: dir, values keep the old wire numbers" {
    try std.testing.expectEqual(@as(u8, 0), @backingInt(Dir.RECV));
    try std.testing.expectEqual(@as(u8, 1), @backingInt(Dir.SEND));
}

test "zix logger: dir, has two directions" {
    try std.testing.expectEqual(@as(usize, 2), @typeInfo(Dir).@"enum".field_names.len);
}

