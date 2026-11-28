//! ZIX Udp log
//!
//! ### file: src/zix/udp/log.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Routes UDP server lifecycle lines to the config logger, or to std.log when
//! there is none.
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
const Config = @import("Config.zig");
const Logger = @import("../logger/Logger.zig");

// --------------------------------------------------------- //
// Public:

/// Emit a server line at the given level.
///
/// Note:
/// - Without a logger the line still reaches std.log, so a release build never
///   loses a failure.
///
/// Param:
/// config - Config (source of the optional logger)
/// level - Logger.Level (severity of the line)
/// fmt - []const u8 (comptime format string)
/// args - anytype (format arguments)
///
/// Return:
/// - void
pub fn logSystem(
    config: Config,
    level: Logger.Level,
    comptime fmt: []const u8,
    args: anytype,
) void {
    if (config.logger) |logger| {
        logger.system(level, "udp", fmt, args);

        return;
    }

    switch (level) {
        .ERROR => std.log.err(fmt, args),
        .WARN => std.log.warn(fmt, args),
        .INFO => std.log.info(fmt, args),
        .DEBUG => std.log.debug(fmt, args),
    }
}

/// Emit a per-datagram warning on the config logger.
///
/// Note:
/// - Without a logger the line is dropped, so a flood of bad datagrams never
///   floods std.log.
///
/// Param:
/// config - Config (source of the optional logger)
/// fmt - []const u8 (comptime format string)
/// args - anytype (format arguments)
///
/// Return:
/// - void
pub fn warnPacket(config: Config, comptime fmt: []const u8, args: anytype) void {
    if (config.logger) |logger| logger.system(.WARN, "udp", fmt, args);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testConfig(logger: ?*Logger) Config {
    return .{
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        .ip = "127.0.0.1",
        .port = 9100,
        .dispatch_model = .ASYNC,
        .logger = logger,
    };
}

test "zix udp: log, logSystem writes to the attached logger" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    var capture = try tmp.dir.createFile(std.testing.io, "capture.log", .{});
    defer capture.close(std.testing.io);

    var logger = try Logger.init(std.testing.allocator, .{
        .console = .ALWAYS,
        .console_min_level = .DEBUG,
        .console_fd = capture.handle,
    });
    defer logger.deinit();

    logSystem(testConfig(&logger), .INFO, "listening on port {d}", .{9054});
    logger.flush();

    const content = try tmp.dir.readFileAlloc(
        std.testing.io,
        "capture.log",
        std.testing.allocator,
        .limited(64 * 1024),
    );
    defer std.testing.allocator.free(content);

    try std.testing.expect(std.mem.indexOf(u8, content, "udp") != null);
    try std.testing.expect(std.mem.indexOf(u8, content, "listening on port 9054") != null);
}

test "zix udp: log, logSystem below the console level writes nothing" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    var capture = try tmp.dir.createFile(std.testing.io, "capture.log", .{});
    defer capture.close(std.testing.io);

    var logger = try Logger.init(std.testing.allocator, .{
        .console = .ALWAYS,
        .console_min_level = .ERROR,
        .console_fd = capture.handle,
    });
    defer logger.deinit();

    logSystem(testConfig(&logger), .INFO, "quiet line {d}", .{1});
    logger.flush();

    const content = try tmp.dir.readFileAlloc(
        std.testing.io,
        "capture.log",
        std.testing.allocator,
        .limited(64 * 1024),
    );
    defer std.testing.allocator.free(content);

    try std.testing.expect(std.mem.indexOf(u8, content, "quiet line") == null);
}

test "zix udp: log, logSystem without a logger falls back to std.log" {
    logSystem(testConfig(null), .INFO, "fallback line {d}", .{1});
    logSystem(testConfig(null), .DEBUG, "fallback line {d}", .{2});
}

test "zix udp: log, warnPacket writes to the attached logger" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    var capture = try tmp.dir.createFile(std.testing.io, "capture.log", .{});
    defer capture.close(std.testing.io);

    var logger = try Logger.init(std.testing.allocator, .{
        .console = .ALWAYS,
        .console_min_level = .DEBUG,
        .console_fd = capture.handle,
    });
    defer logger.deinit();

    warnPacket(testConfig(&logger), "drop: got {d} bytes", .{3});
    logger.flush();

    const content = try tmp.dir.readFileAlloc(
        std.testing.io,
        "capture.log",
        std.testing.allocator,
        .limited(64 * 1024),
    );
    defer std.testing.allocator.free(content);

    try std.testing.expect(std.mem.indexOf(u8, content, "drop: got 3 bytes") != null);
}

test "zix udp: log, warnPacket without a logger is dropped" {
    warnPacket(testConfig(null), "dropped line {d}", .{1});
}

