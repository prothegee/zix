//! ZIX Tcp args
//!
//! ### file: src/zix/tcp/args.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Applies the --ip and --port command line overrides onto a server Config.
//!
//! ### note:
//!
//! A missing or bad value keeps the configured one. Windows and WASI keep the
//! config as is, the std argument iterator there needs an allocator.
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
const builtin = @import("builtin");
const Config = @import("Config.zig");

// --------------------------------------------------------- //
// Private:

/// Whether the std argument iterator works here without an allocator.
const ITERATOR_SUPPORTED = switch (builtin.target.os.tag) {
    .windows, .wasi => false,
    else => true,
};

/// Parse a port number, keep fallback when the text is not a valid u16.
fn parsePort(text: []const u8, fallback: u16) u16 {
    return std.fmt.parseInt(u16, text, 10) catch |err| switch (err) {
        // Not a number or past the u16 max: keep the configured port.
        else => fallback,
    };
}

/// Apply every --ip and --port pair left in iterator onto config.
fn applyPairs(config: Config, iterator: *std.process.Args.Iterator) Config {
    var result = config;

    while (iterator.next()) |arg| {
        if (std.mem.eql(u8, arg, "--ip")) {
            if (iterator.next()) |value| result.ip = value;
        } else if (std.mem.eql(u8, arg, "--port")) {
            if (iterator.next()) |value| result.port = parsePort(value, result.port);
        }
    }

    return result;
}

// --------------------------------------------------------- //
// Public:

/// Return config with the --ip and --port overrides from args applied.
///
/// Note:
/// - The first argument (the program name) is skipped.
/// - A repeated flag keeps the last value.
/// - The ip slice points into args, which lives as long as the process.
///
/// Param:
/// config - Config (base configuration)
/// args - std.process.Args (process arguments)
///
/// Return:
/// - Config (a copy of config with the overrides applied)
pub fn applyServerArgs(config: Config, args: std.process.Args) Config {
    if (comptime !ITERATOR_SUPPORTED) return config;

    var iterator = std.process.Args.Iterator.init(args);
    _ = iterator.skip();

    return applyPairs(config, &iterator);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testConfig() Config {
    return .{
        .io = std.testing.io,
        .ip = "127.0.0.1",
        .port = 9300,
        .dispatch_model = .ASYNC,
    };
}

fn testArgs(comptime vector: []const [*:0]const u8) std.process.Args {
    return .{
        .vector = vector,
    };
}

test "zix tcp: args, parsePort reads a decimal port" {
    try std.testing.expectEqual(@as(u16, 9043), parsePort("9043", 1));
}

test "zix tcp: args, parsePort past the u16 max falls back" {
    try std.testing.expectEqual(@as(u16, 1), parsePort("65536", 1));
}

test "zix tcp: args, parsePort malformed falls back" {
    try std.testing.expectEqual(@as(u16, 1), parsePort("90a3", 1));
}

test "zix tcp: args, parsePort empty falls back" {
    try std.testing.expectEqual(@as(u16, 1), parsePort("", 1));
}

test "zix tcp: args, applyServerArgs without flags keeps the config" {
    if (comptime !ITERATOR_SUPPORTED) return error.SkipZigTest;

    const config = applyServerArgs(testConfig(), testArgs(&.{"prog"}));

    try std.testing.expectEqualStrings("127.0.0.1", config.ip);
    try std.testing.expectEqual(@as(u16, 9300), config.port);
}

test "zix tcp: args, applyServerArgs overrides the port" {
    if (comptime !ITERATOR_SUPPORTED) return error.SkipZigTest;

    const config = applyServerArgs(testConfig(), testArgs(&.{ "prog", "--port", "9043" }));

    try std.testing.expectEqual(@as(u16, 9043), config.port);
}

test "zix tcp: args, applyServerArgs overrides the ip" {
    if (comptime !ITERATOR_SUPPORTED) return error.SkipZigTest;

    const config = applyServerArgs(testConfig(), testArgs(&.{ "prog", "--ip", "0.0.0.0" }));

    try std.testing.expectEqualStrings("0.0.0.0", config.ip);
}

test "zix tcp: args, applyServerArgs keeps the other fields" {
    if (comptime !ITERATOR_SUPPORTED) return error.SkipZigTest;

    var base = testConfig();
    base.workers = 3;

    const config = applyServerArgs(base, testArgs(&.{ "prog", "--port", "9043" }));

    try std.testing.expectEqual(@as(usize, 3), config.workers);
}

test "zix tcp: args, applyServerArgs with a bad port keeps the port" {
    if (comptime !ITERATOR_SUPPORTED) return error.SkipZigTest;

    const config = applyServerArgs(testConfig(), testArgs(&.{ "prog", "--port", "nope" }));

    try std.testing.expectEqual(@as(u16, 9300), config.port);
}

test "zix tcp: args, applyServerArgs with a missing port value keeps the port" {
    if (comptime !ITERATOR_SUPPORTED) return error.SkipZigTest;

    const config = applyServerArgs(testConfig(), testArgs(&.{ "prog", "--port" }));

    try std.testing.expectEqual(@as(u16, 9300), config.port);
}

test "zix tcp: args, applyServerArgs with a missing ip value keeps the ip" {
    if (comptime !ITERATOR_SUPPORTED) return error.SkipZigTest;

    const config = applyServerArgs(testConfig(), testArgs(&.{ "prog", "--ip" }));

    try std.testing.expectEqualStrings("127.0.0.1", config.ip);
}

test "zix tcp: args, applyServerArgs ignores unknown flags" {
    if (comptime !ITERATOR_SUPPORTED) return error.SkipZigTest;

    const config = applyServerArgs(
        testConfig(),
        testArgs(&.{ "prog", "--verbose", "--port", "9043" }),
    );

    try std.testing.expectEqual(@as(u16, 9043), config.port);
}

test "zix tcp: args, applyServerArgs keeps the last repeated port" {
    if (comptime !ITERATOR_SUPPORTED) return error.SkipZigTest;

    const config = applyServerArgs(
        testConfig(),
        testArgs(&.{ "prog", "--port", "9001", "--port", "9002" }),
    );

    try std.testing.expectEqual(@as(u16, 9002), config.port);
}

test "zix tcp: args, applyServerArgs skips the program name" {
    if (comptime !ITERATOR_SUPPORTED) return error.SkipZigTest;

    const config = applyServerArgs(testConfig(), testArgs(&.{ "--port", "9043" }));

    try std.testing.expectEqual(@as(u16, 9300), config.port);
}

test "zix tcp: args, applyServerArgs with empty args keeps the config" {
    if (comptime !ITERATOR_SUPPORTED) return error.SkipZigTest;

    const config = applyServerArgs(testConfig(), testArgs(&.{}));

    try std.testing.expectEqual(@as(u16, 9300), config.port);
}

