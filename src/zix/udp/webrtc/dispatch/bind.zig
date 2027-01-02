//! ZIX Webrtc dispatch bind
//!
//! ### file: src/zix/udp/webrtc/dispatch/bind.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Binds the UDP socket a WebRTC worker receives on.
//!
//! ### note:
//!
//! - `portable` gives a std.Io socket for .ASYNC, `worker` a raw SO_REUSEPORT descriptor for the
//!   two Linux models.
//! - SO_REUSEPORT picks a worker by the 4-tuple, which is also what names a WebRTC peer, so all
//!   datagrams of one peer reach the worker that holds it.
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
const ServerConfig = @import("../ServerConfig.zig");
const log = @import("../log.zig");
const socket = @import("../../datagram/socket.zig");

// --------------------------------------------------------- //
// Private:

/// Map a socket error onto the same condition of this module.
fn socketError(err: socket.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixUdp_Socket_ParseFailed => Error.ZixWebrtc_Bind_ParseFailed,
        error.ZixUdp_Socket_SocketFailed => Error.ZixWebrtc_Bind_SocketFailed,
        error.ZixUdp_Socket_ReusePortFailed => Error.ZixWebrtc_Bind_ReusePortFailed,
        error.ZixUdp_Socket_BindFailed => Error.ZixWebrtc_Bind_BindFailed,
    };
}

/// Log a refused bind.
fn logRefused(config: ServerConfig, reason: []const u8) void {
    log.logSystem(
        config,
        .ERROR,
        "could not bind {s}:{d} ({s})",
        .{ config.ip, config.port, reason },
    );
}

/// Ask the kernel for one socket buffer size.
fn setBuffer(handle: std.posix.socket_t, option: u32, bytes: usize) void {
    if (bytes == 0) return;

    const want = std.mem.toBytes(@as(c_int, @intCast(@min(bytes, std.math.maxInt(c_int)))));
    std.posix.setsockopt(
        handle,
        std.posix.SOL.SOCKET,
        option,
        &want,
    ) catch |err| switch (err) {
        // Best effort: a refused request keeps the kernel default.
        else => {},
    };
}

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// config.ip is not an address of this machine's resolver
    /// E.Q.: error.ZixUdp_Socket_ParseFailed
    ZixWebrtc_Bind_ParseFailed,
    /// E.Q.: error.ZixUdp_Socket_SocketFailed
    ZixWebrtc_Bind_SocketFailed,
    /// E.Q.: error.ZixUdp_Socket_ReusePortFailed
    ZixWebrtc_Bind_ReusePortFailed,
    /// E.Q.: error.ZixUdp_Socket_BindFailed
    ZixWebrtc_Bind_BindFailed,
};

/// Bind the std.Io socket of the .ASYNC model.
///
/// Note:
/// - Windows keeps the default socket buffers: std has no setsockopt there.
///
/// Param:
/// config - ServerConfig
///
/// Return:
/// - std.Io.net.Socket (caller closes it)
/// - Error.ZixWebrtc_Bind_ParseFailed, Error.ZixWebrtc_Bind_BindFailed
pub fn portable(config: ServerConfig) Error!std.Io.net.Socket {
    const address = std.Io.net.IpAddress.resolve(
        config.io,
        config.ip,
        config.port,
    ) catch |err| switch (err) {
        else => {
            logRefused(config, @errorName(err));

            return Error.ZixWebrtc_Bind_ParseFailed;
        },
    };

    const bound = address.bind(config.io, .{
        .mode = .dgram,
        .protocol = .udp,
    }) catch |err| switch (err) {
        else => {
            logRefused(config, @errorName(err));

            return Error.ZixWebrtc_Bind_BindFailed;
        },
    };

    if (comptime builtin.target.os.tag != .windows) {
        setBuffer(bound.handle, std.posix.SO.RCVBUF, config.socket_rcvbuf);
        setBuffer(bound.handle, std.posix.SO.SNDBUF, config.socket_sndbuf);
    }

    return bound;
}

/// Bind the SO_REUSEPORT descriptor of one .EPOLL or .URING worker.
///
/// Param:
/// config - ServerConfig
///
/// Return:
/// - std.posix.socket_t (caller closes it with the datagram socket module)
/// - Error.ZixWebrtc_Bind_ParseFailed, Error.ZixWebrtc_Bind_SocketFailed,
///   Error.ZixWebrtc_Bind_ReusePortFailed, Error.ZixWebrtc_Bind_BindFailed
pub fn worker(config: ServerConfig) Error!std.posix.socket_t {
    const fd = socket.open(config.ip, config.port, true) catch |err| {
        logRefused(config, @errorName(err));

        return socketError(err);
    };
    socket.setSocketBuffers(fd, config.socket_rcvbuf, config.socket_sndbuf);

    return fd;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const Logger = @import("../../../logger/Logger.zig");

const IS_LINUX = builtin.target.os.tag == .linux;

fn testConfig(ip: []const u8, port: u16, logger: ?*Logger) ServerConfig {
    return .{
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        .ip = ip,
        .port = port,
        .dispatch_model = .ASYNC,
        .logger = logger,
    };
}

/// A logger with no console and no file, for lines a test expects.
fn testQuietLogger() !Logger {
    return Logger.init(std.testing.allocator, .{ .console = .OFF });
}

test "zix webrtc dispatch: bind, portable gives a bound socket" {
    const bound = try portable(testConfig("127.0.0.1", 0, null));
    defer bound.close(std.testing.io);

    try std.testing.expect(bound.address.getPort() != 0);
}

test "zix webrtc dispatch: bind, portable on a taken port fails" {
    var logger = try testQuietLogger();
    defer logger.deinit();

    const first = try portable(testConfig("127.0.0.1", 0, null));
    defer first.close(std.testing.io);

    try std.testing.expectError(
        Error.ZixWebrtc_Bind_BindFailed,
        portable(testConfig("127.0.0.1", first.address.getPort(), &logger)),
    );
}

test "zix webrtc dispatch: bind, portable with a malformed address fails" {
    var logger = try testQuietLogger();
    defer logger.deinit();

    try std.testing.expectError(
        Error.ZixWebrtc_Bind_ParseFailed,
        portable(testConfig("not an address", 0, &logger)),
    );
}

test "zix webrtc dispatch: bind, two workers share one port" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    const first = try worker(testConfig("127.0.0.1", 19094, null));
    defer socket.close(first);

    const second = try worker(testConfig("127.0.0.1", 19094, null));
    defer socket.close(second);

    try std.testing.expect(first != second);
}

test "zix webrtc dispatch: bind, worker with a malformed address fails" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var logger = try testQuietLogger();
    defer logger.deinit();

    try std.testing.expectError(
        Error.ZixWebrtc_Bind_ParseFailed,
        worker(testConfig("not an address", 19094, &logger)),
    );
}

