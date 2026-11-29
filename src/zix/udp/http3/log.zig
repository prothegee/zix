//! ZIX Http3 log
//!
//! ### file: src/zix/udp/http3/log.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Server logging for zix.Http3: lifecycle lines through logSystem and one
//! access record per served request.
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
const Request = @import("Request.zig");
const Response = @import("Response.zig");
const Logger = @import("../../logger/Logger.zig");
const peer_address = @import("../../utils/peer_address.zig");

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
        logger.system(level, "http3", fmt, args);

        return;
    }

    switch (level) {
        .ERROR => std.log.err(fmt, args),
        .WARN => std.log.warn(fmt, args),
        .INFO => std.log.info(fmt, args),
        .DEBUG => std.log.debug(fmt, args),
    }
}

/// Record one served request, when a logger is attached.
///
/// Note:
/// - The client is named from the QUIC connection's peer. The request carries
///   no proxy headers, user agent, or origin, so those print as "-".
/// - Call it where status and body length are known: after the handler, before
///   the response is framed.
///
/// Param:
/// config - Config (source of the optional logger)
/// req - *const Request (method and path)
/// res - *const Response (status and body length)
/// peer - std.posix.sockaddr.in6 (the connection's peer)
///
/// Return:
/// - void
pub fn writeAccessRecord(
    config: Config,
    req: *const Request,
    res: *const Response,
    peer: std.posix.sockaddr.in6,
) void {
    const logger = config.logger orelse return;

    var peer_buf: [peer_address.MAX_LEN]u8 = undefined;
    logger.access(
        "http3",
        req.method,
        req.path,
        res.status,
        res.body.len,
        peer_address.hostFromIn6(peer, &peer_buf),
        "",
        "",
    );
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testConfig(logger: ?*Logger) Config {
    return .{
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        .ip = "127.0.0.1",
        .port = 0,
        .dispatch_model = .ASYNC,
        .logger = logger,
    };
}

fn testLogger(capture: std.Io.File, min_level: Logger.Level) !Logger {
    return Logger.init(std.testing.allocator, .{
        .console = .ALWAYS,
        .console_min_level = min_level,
        .console_fd = capture.handle,
    });
}

fn testRead(dir: std.Io.Dir) ![]u8 {
    return dir.readFileAlloc(
        std.testing.io,
        "capture.log",
        std.testing.allocator,
        .limited(64 * 1024),
    );
}

test "zix http3: log, logSystem writes to the attached logger" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var capture = try tmp.dir.createFile(std.testing.io, "capture.log", .{});
    defer capture.close(std.testing.io);

    var logger = try testLogger(capture, .DEBUG);
    defer logger.deinit();
    logSystem(testConfig(&logger), .INFO, "listening on port {d}", .{9063});
    logger.flush();

    const content = try testRead(tmp.dir);
    defer std.testing.allocator.free(content);

    try std.testing.expect(std.mem.indexOf(u8, content, "http3") != null);
    try std.testing.expect(std.mem.indexOf(u8, content, "listening on port 9063") != null);
}

test "zix http3: log, logSystem below the console level writes nothing" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var capture = try tmp.dir.createFile(std.testing.io, "capture.log", .{});
    defer capture.close(std.testing.io);

    var logger = try testLogger(capture, .ERROR);
    defer logger.deinit();
    logSystem(testConfig(&logger), .INFO, "quiet line {d}", .{1});
    logger.flush();

    const content = try testRead(tmp.dir);
    defer std.testing.allocator.free(content);

    try std.testing.expect(std.mem.indexOf(u8, content, "quiet line") == null);
}

test "zix http3: log, logSystem without a logger falls back to std.log" {
    logSystem(testConfig(null), .INFO, "fallback line {d}", .{1});
    logSystem(testConfig(null), .DEBUG, "fallback line {d}", .{2});
}

test "zix http3: log, writeAccessRecord names the engine and an IPv4 peer" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var capture = try tmp.dir.createFile(std.testing.io, "capture.log", .{});
    defer capture.close(std.testing.io);

    var logger = try testLogger(capture, .DEBUG);
    defer logger.deinit();

    const req: Request = .{
        .method = "GET",
        .path = "/assets/app.js",
    };
    const res: Response = .{
        .status = 200,
        .body = "console.log(1)",
    };
    var peer = std.mem.zeroes(std.posix.sockaddr.in6);
    peer.addr = .{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, 203, 0, 113, 7 };

    writeAccessRecord(testConfig(&logger), &req, &res, peer);
    logger.flush();

    const content = try testRead(tmp.dir);
    defer std.testing.allocator.free(content);
    const expected = "[http3:access] GET /assets/app.js 200 14 " ++
        "\"203.0.113.7\" \"-\" \"-\"";

    try std.testing.expect(std.mem.indexOf(u8, content, expected) != null);
}

test "zix http3: log, writeAccessRecord files a 404 at WARN with an IPv6 peer" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var capture = try tmp.dir.createFile(std.testing.io, "capture.log", .{});
    defer capture.close(std.testing.io);

    var logger = try testLogger(capture, .DEBUG);
    defer logger.deinit();

    const req: Request = .{
        .method = "GET",
        .path = "/missing",
    };
    const res: Response = .{
        .status = 404,
    };
    var peer = std.mem.zeroes(std.posix.sockaddr.in6);
    peer.addr = .{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1 };

    writeAccessRecord(testConfig(&logger), &req, &res, peer);
    logger.flush();

    const content = try testRead(tmp.dir);
    defer std.testing.allocator.free(content);
    const expected = "[http3:access] GET /missing 404 0 \"::1\" \"-\" \"-\"";

    try std.testing.expect(std.mem.indexOf(u8, content, "WARN") != null);
    try std.testing.expect(std.mem.indexOf(u8, content, expected) != null);
}

test "zix http3: log, writeAccessRecord without a logger writes nothing" {
    const req: Request = .{
        .method = "GET",
        .path = "/",
    };
    const res: Response = .{};

    writeAccessRecord(testConfig(null), &req, &res, std.mem.zeroes(std.posix.sockaddr.in6));
}

