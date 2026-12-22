//! ZIX Logger console mode
//!
//! ### file: src/zix/logger/console_mode.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! When the logger writes records to the console: never, only in a debug
//! build, or always.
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

/// Console output mode.
pub const ConsoleMode = enum(u8) {
    /// No console output.
    OFF = 0,
    /// Console output only when the build mode is Debug.
    DEBUG_ONLY = 1,
    /// Console output in every build mode.
    ALWAYS = 2,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix logger: console mode, values keep the old wire numbers" {
    try std.testing.expectEqual(@as(u8, 0), @backingInt(ConsoleMode.OFF));
    try std.testing.expectEqual(@as(u8, 1), @backingInt(ConsoleMode.DEBUG_ONLY));
    try std.testing.expectEqual(@as(u8, 2), @backingInt(ConsoleMode.ALWAYS));
}

test "zix logger: console mode, has three modes" {
    try std.testing.expectEqual(
        @as(usize, 3),
        @typeInfo(ConsoleMode).@"enum".field_names.len,
    );
}

