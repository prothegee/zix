//! ZIX Logger Config
//!
//! ### file: src/zix/logger/Config.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Settings for one logger: console mode and level, file path and level,
//! rotation size, and write buffer size.
//!
//! ### note:
//!
//! `save_path` must already exist. The logger does not create it, and an
//! empty `save_path` turns file logging off.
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
const ConsoleMode = @import("console_mode.zig").ConsoleMode;
const Level = @import("format.zig").Level;

// --------------------------------------------------------- //
// Fields:

/// Console output mode.
console: ConsoleMode = .OFF,
/// Minimum level for console output.
console_min_level: Level = .INFO,
/// Console descriptor. null means stderr.
console_fd: ?std.posix.fd_t = null,
/// Root directory for log files. Must already exist.
save_path: []const u8 = "",
/// Base name for log files.
save_file: []const u8 = "log",
/// Minimum level for file output.
save_min_level: Level = .INFO,
/// Lines per file before rotating.
max_lines: u64 = 1_000_000,
/// Bytes per write buffer, raised to fit one whole record.
write_buf_size: usize = 128 * 1024,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix logger: Config, defaults match the old logger" {
    const config = Self{};

    try std.testing.expectEqual(ConsoleMode.OFF, config.console);
    try std.testing.expectEqual(Level.INFO, config.console_min_level);
    try std.testing.expectEqual(@as(?std.posix.fd_t, null), config.console_fd);
    try std.testing.expectEqualStrings("", config.save_path);
    try std.testing.expectEqualStrings("log", config.save_file);
    try std.testing.expectEqual(Level.INFO, config.save_min_level);
    try std.testing.expectEqual(@as(u64, 1_000_000), config.max_lines);
    try std.testing.expectEqual(@as(usize, 128 * 1024), config.write_buf_size);
}

test "zix logger: Config, a partial literal keeps the other defaults" {
    const config = Self{
        .console = .ALWAYS,
        .max_lines = 10,
    };

    try std.testing.expectEqual(ConsoleMode.ALWAYS, config.console);
    try std.testing.expectEqual(@as(u64, 10), config.max_lines);
    try std.testing.expectEqualStrings("log", config.save_file);
    try std.testing.expectEqual(@as(usize, 128 * 1024), config.write_buf_size);
}

