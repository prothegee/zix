//! ZIX Webrtc log
//!
//! ### file: src/zix/udp/webrtc/log.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Log helper of the WebRTC engine: one place that picks the config logger or std.log.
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
const ServerConfig = @import("ServerConfig.zig");
const Logger = @import("../../logger/Logger.zig");

// --------------------------------------------------------- //
// Public:

/// Emit a server line at the given level.
///
/// Note:
/// - Without a logger the line still reaches std.log, so a release build never loses a failure.
///
/// Param:
/// config - ServerConfig (source of the optional logger)
/// level - Logger.Level (severity of the line)
/// fmt - []const u8 (comptime format string)
/// args - anytype (format arguments)
///
/// Return:
/// - void
pub fn logSystem(
    config: ServerConfig,
    level: Logger.Level,
    comptime fmt: []const u8,
    args: anytype,
) void {
    if (config.logger) |logger| {
        logger.system(level, "webrtc", fmt, args);

        return;
    }

    switch (level) {
        .ERROR => std.log.err(fmt, args),
        .WARN => std.log.warn(fmt, args),
        .INFO => std.log.info(fmt, args),
        .DEBUG => std.log.debug(fmt, args),
    }
}

/// Emit a line about one peer or one datagram on the config logger.
///
/// Note:
/// - Without a logger the line is dropped, so a busy server never floods std.log.
///
/// Param:
/// config - ServerConfig (source of the optional logger)
/// level - Logger.Level (severity of the line)
/// fmt - []const u8 (comptime format string)
/// args - anytype (format arguments)
///
/// Return:
/// - void
pub fn logPeer(
    config: ServerConfig,
    level: Logger.Level,
    comptime fmt: []const u8,
    args: anytype,
) void {
    if (config.logger) |logger| logger.system(level, "webrtc", fmt, args);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

/// Run one log call against a file backed logger and return what it wrote.
fn testCapture(out: []u8, comptime emit: fn (ServerConfig) void) ![]const u8 {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    var capture = try tmp.dir.createFile(std.testing.io, "capture.log", .{});
    defer capture.close(std.testing.io);

    var logger = try Logger.init(std.testing.allocator, .{
        .console = .ALWAYS,
        .console_min_level = .DEBUG,
        .console_fd = capture.handle,
    });
    emit(testConfig(&logger));
    logger.deinit();

    return tmp.dir.readFile(std.testing.io, "capture.log", out);
}

fn testConfig(logger: ?*Logger) ServerConfig {
    return .{
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        .ip = "127.0.0.1",
        .port = 9083,
        .dispatch_model = .ASYNC,
        .logger = logger,
    };
}

fn testSystemLine(config: ServerConfig) void {
    logSystem(config, .INFO, "listening on port {d}", .{9083});
}

fn testWarnLine(config: ServerConfig) void {
    logPeer(config, .WARN, "dropped {d} bytes", .{1501});
}

test "zix webrtc: log, logSystem writes to the attached logger" {
    var out: [512]u8 = undefined;
    const text = try testCapture(&out, testSystemLine);

    try std.testing.expect(std.mem.indexOf(u8, text, "listening on port 9083") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "webrtc") != null);
}

test "zix webrtc: log, logPeer writes to the attached logger" {
    var out: [512]u8 = undefined;
    const text = try testCapture(&out, testWarnLine);

    try std.testing.expect(std.mem.indexOf(u8, text, "dropped 1501 bytes") != null);
}

test "zix webrtc: log, logPeer without a logger drops the line" {
    logPeer(testConfig(null), .WARN, "never printed {d}", .{1});
}

