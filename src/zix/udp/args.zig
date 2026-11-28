//! ZIX Udp args
//!
//! ### file: src/zix/udp/args.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Applies the --ip and --port command line overrides onto a UDP server Config.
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
        .allocator = std.testing.allocator,
        .ip = "127.0.0.1",
        .port = 9100,
        .dispatch_model = .ASYNC,
    };
}

fn testArgs(comptime vector: []const [*:0]const u8) std.process.Args {
    return .{
        .vector = vector,
    };
}

test "zix udp: args, parsePort reads a decimal port" {
    try std.testing.expectEqual(@as(u16, 9054), parsePort("9054", 1));
}

test "zix udp: args, parsePort past the u16 max falls back" {
    try std.testing.expectEqual(@as(u16, 1), parsePort("65536", 1));
}

test "zix udp: args, parsePort malformed falls back" {
    try std.testing.expectEqual(@as(u16, 1), parsePort("90a4", 1));
}

test "zix udp: args, parsePort negative falls back" {
    try std.testing.expectEqual(@as(u16, 1), parsePort("-1", 1));
}

test "zix udp: args, parsePort empty falls back" {
    try std.testing.expectEqual(@as(u16, 1), parsePort("", 1));
}

test "zix udp: args, applyServerArgs without flags keeps the config" {
    if (comptime !ITERATOR_SUPPORTED) return error.SkipZigTest;

    const config = applyServerArgs(testConfig(), testArgs(&.{"prog"}));

    try std.testing.expectEqualStrings("127.0.0.1", config.ip);
    try std.testing.expectEqual(@as(u16, 9100), config.port);
}

test "zix udp: args, applyServerArgs overrides the port" {
    if (comptime !ITERATOR_SUPPORTED) return error.SkipZigTest;

    const config = applyServerArgs(testConfig(), testArgs(&.{ "prog", "--port", "9054" }));

    try std.testing.expectEqual(@as(u16, 9054), config.port);
}

test "zix udp: args, applyServerArgs overrides the ip" {
    if (comptime !ITERATOR_SUPPORTED) return error.SkipZigTest;

    const config = applyServerArgs(testConfig(), testArgs(&.{ "prog", "--ip", "0.0.0.0" }));

    try std.testing.expectEqualStrings("0.0.0.0", config.ip);
}

test "zix udp: args, applyServerArgs keeps the other fields" {
    if (comptime !ITERATOR_SUPPORTED) return error.SkipZigTest;

    var base = testConfig();
    base.broadcast = true;
    base.recv_batch = 8;

    const config = applyServerArgs(base, testArgs(&.{ "prog", "--port", "9054" }));

    try std.testing.expect(config.broadcast);
    try std.testing.expectEqual(@as(usize, 8), config.recv_batch);
}

test "zix udp: args, applyServerArgs with a bad port keeps the port" {
    if (comptime !ITERATOR_SUPPORTED) return error.SkipZigTest;

    const config = applyServerArgs(testConfig(), testArgs(&.{ "prog", "--port", "nope" }));

    try std.testing.expectEqual(@as(u16, 9100), config.port);
}

test "zix udp: args, applyServerArgs with a missing port value keeps the port" {
    if (comptime !ITERATOR_SUPPORTED) return error.SkipZigTest;

    const config = applyServerArgs(testConfig(), testArgs(&.{ "prog", "--port" }));

    try std.testing.expectEqual(@as(u16, 9100), config.port);
}

test "zix udp: args, applyServerArgs with a missing ip value keeps the ip" {
    if (comptime !ITERATOR_SUPPORTED) return error.SkipZigTest;

    const config = applyServerArgs(testConfig(), testArgs(&.{ "prog", "--ip" }));

    try std.testing.expectEqualStrings("127.0.0.1", config.ip);
}

test "zix udp: args, applyServerArgs ignores unknown flags" {
    if (comptime !ITERATOR_SUPPORTED) return error.SkipZigTest;

    const config = applyServerArgs(
        testConfig(),
        testArgs(&.{ "prog", "--verbose", "--port", "9054" }),
    );

    try std.testing.expectEqual(@as(u16, 9054), config.port);
}

test "zix udp: args, applyServerArgs keeps the last repeated port" {
    if (comptime !ITERATOR_SUPPORTED) return error.SkipZigTest;

    const config = applyServerArgs(
        testConfig(),
        testArgs(&.{ "prog", "--port", "9001", "--port", "9002" }),
    );

    try std.testing.expectEqual(@as(u16, 9002), config.port);
}

test "zix udp: args, applyServerArgs skips the program name" {
    if (comptime !ITERATOR_SUPPORTED) return error.SkipZigTest;

    const config = applyServerArgs(testConfig(), testArgs(&.{ "--port", "9054" }));

    try std.testing.expectEqual(@as(u16, 9100), config.port);
}

test "zix udp: args, applyServerArgs with empty args keeps the config" {
    if (comptime !ITERATOR_SUPPORTED) return error.SkipZigTest;

    const config = applyServerArgs(testConfig(), testArgs(&.{}));

    try std.testing.expectEqual(@as(u16, 9100), config.port);
}

test "zix udp: args, applyServerArgs accepts a port override of 0" {
    if (comptime !ITERATOR_SUPPORTED) return error.SkipZigTest;

    const config = applyServerArgs(testConfig(), testArgs(&.{ "prog", "--port", "0" }));

    try std.testing.expectEqual(@as(u16, 0), config.port);
}

