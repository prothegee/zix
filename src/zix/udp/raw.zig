//! ZIX Udp raw
//!
//! ### file: src/zix/udp/raw.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Raw UDP server: Raw(handler) serves variable-length datagrams up to
//! max_recv_buf, the handler replies through a Sink.
//!
//! ### note:
//!
//! A generic factory: the record is shaped by handler, so it is the returned
//! type, not a file-scope struct. run() picks the dispatch model. .EPOLL and
//! .URING are Linux only, .IOCP and .KQUEUE are not served by UDP.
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
const HandlerFn = @import("handler.zig").HandlerFn;
const args_mod = @import("args.zig");
const async_model = @import("dispatch/async.zig");
const log = @import("log.zig");

// --------------------------------------------------------- //
// Private:

const IS_LINUX = builtin.target.os.tag == .linux;

/// The .EPOLL module, or an empty one off Linux where it is never used.
const epoll_model = if (IS_LINUX) @import("dispatch/epoll.zig") else struct {};

/// The .URING module, or an empty one off Linux where it is never used.
const uring_model = if (IS_LINUX) @import("dispatch/uring.zig") else struct {};

/// Log and return the unsupported model error.
fn unsupported(config: Config) Error {
    log.logSystem(
        config,
        .ERROR,
        "{s} dispatch is not available for UDP here, use .ASYNC",
        .{@tagName(config.dispatch_model)},
    );

    return Error.ZixUdp_Raw_DispatchModelUnsupported;
}

/// Map an .ASYNC error onto the same condition of this module.
fn asyncError(err: async_model.Error) Error {
    return switch (err) {
        error.ZixUdp_Async_ParseFailed => Error.ZixUdp_Raw_ParseFailed,
        error.ZixUdp_Async_SocketFailed => Error.ZixUdp_Raw_SocketFailed,
        error.ZixUdp_Async_ReusePortFailed => Error.ZixUdp_Raw_ReusePortFailed,
        error.ZixUdp_Async_BindFailed => Error.ZixUdp_Raw_BindFailed,
        error.ZixUdp_Async_OutOfMemory => Error.ZixUdp_Raw_OutOfMemory,
        error.ZixUdp_Async_RecvFailed => Error.ZixUdp_Raw_RecvFailed,
        error.ZixUdp_Async_SendFailed => Error.ZixUdp_Raw_SendFailed,
    };
}

/// Run the .ASYNC model, its errors mapped into this module's set.
fn runAsync(comptime handler: HandlerFn, config: Config) Error!void {
    return async_model.run(handler, config) catch |err| asyncError(err);
}

/// Run the .EPOLL model, its errors mapped into this module's set.
fn runEpoll(comptime handler: HandlerFn, config: Config) Error!void {
    if (comptime !IS_LINUX) return unsupported(config);

    return epoll_model.run(handler, config) catch |err| switch (err) {
        error.ZixUdp_Epoll_DispatchModelUnsupported => Error.ZixUdp_Raw_DispatchModelUnsupported,
        error.ZixUdp_Epoll_ParseFailed => Error.ZixUdp_Raw_ParseFailed,
        error.ZixUdp_Epoll_SocketFailed => Error.ZixUdp_Raw_SocketFailed,
        error.ZixUdp_Epoll_ReusePortFailed => Error.ZixUdp_Raw_ReusePortFailed,
        error.ZixUdp_Epoll_BindFailed => Error.ZixUdp_Raw_BindFailed,
        error.ZixUdp_Epoll_OutOfMemory => Error.ZixUdp_Raw_OutOfMemory,
        error.ZixUdp_Epoll_SpawnFailed => Error.ZixUdp_Raw_SpawnFailed,
        error.ZixUdp_Epoll_SetupFailed => Error.ZixUdp_Raw_SetupFailed,
    };
}

/// Run the .URING model, its errors mapped into this module's set.
fn runUring(comptime handler: HandlerFn, config: Config) Error!void {
    if (comptime !IS_LINUX) return unsupported(config);

    return uring_model.run(handler, config) catch |err| switch (err) {
        error.ZixUdp_Uring_DispatchModelUnsupported => Error.ZixUdp_Raw_DispatchModelUnsupported,
        error.ZixUdp_Uring_ParseFailed => Error.ZixUdp_Raw_ParseFailed,
        error.ZixUdp_Uring_SocketFailed => Error.ZixUdp_Raw_SocketFailed,
        error.ZixUdp_Uring_ReusePortFailed => Error.ZixUdp_Raw_ReusePortFailed,
        error.ZixUdp_Uring_BindFailed => Error.ZixUdp_Raw_BindFailed,
        error.ZixUdp_Uring_OutOfMemory => Error.ZixUdp_Raw_OutOfMemory,
        error.ZixUdp_Uring_SpawnFailed => Error.ZixUdp_Raw_SpawnFailed,
        error.ZixUdp_Uring_SetupFailed => Error.ZixUdp_Raw_SetupFailed,
    };
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// config.port is 0
    ZixUdp_Raw_PortNotConfigured,
    /// The dispatch model cannot run here
    /// E.Q.: error.ZixUdp_Epoll_DispatchModelUnsupported,
    /// error.ZixUdp_Uring_DispatchModelUnsupported
    ZixUdp_Raw_DispatchModelUnsupported,
    /// E.Q.: error.ZixUdp_Async_ParseFailed, error.ZixUdp_Epoll_ParseFailed,
    /// error.ZixUdp_Uring_ParseFailed
    ZixUdp_Raw_ParseFailed,
    /// E.Q.: error.ZixUdp_Async_SocketFailed, error.ZixUdp_Epoll_SocketFailed,
    /// error.ZixUdp_Uring_SocketFailed
    ZixUdp_Raw_SocketFailed,
    /// E.Q.: error.ZixUdp_Async_ReusePortFailed, error.ZixUdp_Epoll_ReusePortFailed,
    /// error.ZixUdp_Uring_ReusePortFailed
    ZixUdp_Raw_ReusePortFailed,
    /// E.Q.: error.ZixUdp_Async_BindFailed, error.ZixUdp_Epoll_BindFailed,
    /// error.ZixUdp_Uring_BindFailed
    ZixUdp_Raw_BindFailed,
    /// E.Q.: error.ZixUdp_Async_OutOfMemory, error.ZixUdp_Epoll_OutOfMemory,
    /// error.ZixUdp_Uring_OutOfMemory
    ZixUdp_Raw_OutOfMemory,
    /// E.Q.: error.ZixUdp_Async_RecvFailed
    ZixUdp_Raw_RecvFailed,
    /// E.Q.: error.ZixUdp_Async_SendFailed
    ZixUdp_Raw_SendFailed,
    /// E.Q.: error.ZixUdp_Epoll_SpawnFailed, error.ZixUdp_Uring_SpawnFailed
    ZixUdp_Raw_SpawnFailed,
    /// E.Q.: error.ZixUdp_Epoll_SetupFailed, error.ZixUdp_Uring_SetupFailed
    ZixUdp_Raw_SetupFailed,
};

/// Raw UDP server bound to handler.
///
/// Usage:
/// ```zig
/// fn echo(dg: []const u8, _: *const std.Io.net.IpAddress, sink: *zix.Udp.Sink) void {
///     sink.reply(dg);
/// }
///
/// var server = try zix.Udp.Raw(echo).init(config, .{});
/// defer server.deinit();
///
/// try server.run();
/// ```
///
/// Param:
/// handler - comptime HandlerFn (one call per datagram)
///
/// Return:
/// - type (the server record with init, deinit, and run)
pub fn Raw(comptime handler: HandlerFn) type {
    return struct {
        config: Config,

        const Self = @This();

        /// Create a server.
        ///
        /// Note:
        /// - args is std.process.Args or .{}. With config.allow_args set, its
        ///   --ip and --port override the config, otherwise it is ignored.
        ///
        /// Param:
        /// config - Config (server configuration)
        /// args - anytype (std.process.Args, or .{} for none)
        ///
        /// Return:
        /// - Self
        /// - Error.ZixUdp_Raw_PortNotConfigured when the final port is 0
        pub fn init(config: Config, args: anytype) Error!Self {
            var resolved = config;
            if (comptime @TypeOf(args) == std.process.Args) {
                if (resolved.allow_args) resolved = args_mod.applyServerArgs(resolved, args);
            }

            if (resolved.port == 0) return Error.ZixUdp_Raw_PortNotConfigured;

            return .{
                .config = resolved,
            };
        }

        /// No-op: run() releases its sockets, batches, and workers itself.
        pub fn deinit(self: *Self) void {
            _ = self;
        }

        /// Bind and serve on the configured dispatch model.
        ///
        /// Note:
        /// - .ASYNC returns once config.io cancels it. .EPOLL and .URING
        ///   serve until the process ends.
        /// - An unsupported model is refused before anything binds.
        ///
        /// Return:
        /// - void when the serve loop ends
        /// - Error.ZixUdp_Raw_DispatchModelUnsupported for .IOCP, .KQUEUE, or
        ///   .EPOLL and .URING off Linux
        /// - Error.ZixUdp_Raw_ParseFailed when config.ip is not an IP address
        /// - Error.ZixUdp_Raw_SocketFailed when a socket cannot be created
        /// - Error.ZixUdp_Raw_ReusePortFailed when SO_REUSEPORT is refused
        /// - Error.ZixUdp_Raw_BindFailed when a bind fails
        /// - Error.ZixUdp_Raw_OutOfMemory when a batch or table cannot be allocated
        /// - Error.ZixUdp_Raw_SpawnFailed when a worker thread cannot start
        /// - Error.ZixUdp_Raw_SetupFailed when a worker loop cannot set up or run
        pub fn run(self: *const Self) Error!void {
            return switch (self.config.dispatch_model) {
                .ASYNC => runAsync(handler, self.config),
                .EPOLL => runEpoll(handler, self.config),
                .URING => runUring(handler, self.config),
                .IOCP,
                .KQUEUE,
                => unsupported(self.config),
            };
        }
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const Logger = @import("../logger/Logger.zig");
const Sink = @import("Sink.zig");
const socket_poll = @import("../utils/socket/poll.zig");

fn testNoop(_: []const u8, _: *const std.Io.net.IpAddress, _: *Sink) void {}

fn testEcho(datagram: []const u8, _: *const std.Io.net.IpAddress, sink: *Sink) void {
    sink.reply(datagram);
}

const TestServer = Raw(testNoop);

const EchoServer = Raw(testEcho);

fn testConfig(port: u16, logger: ?*Logger) Config {
    return .{
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        .ip = "127.0.0.1",
        .port = port,
        .dispatch_model = .ASYNC,
        .logger = logger,
    };
}

fn testArgs(comptime vector: []const [*:0]const u8) std.process.Args {
    return .{
        .vector = vector,
    };
}

/// Bind a loopback std.Io UDP socket on a free port.
fn testBind() !std.Io.net.Socket {
    const local = try std.Io.net.IpAddress.parse("127.0.0.1", 0);

    return local.bind(std.testing.io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
}

/// A loopback UDP port that was free a moment ago.
fn testFreePort() !u16 {
    const probe = try testBind();
    defer probe.close(std.testing.io);

    return probe.address.getPort();
}

/// run() of server, as a concurrent task body.
fn testRun(server: *const EchoServer) Error!void {
    return server.run();
}

test "zix udp: Raw, asyncError keeps the condition name" {
    try std.testing.expectEqual(
        Error.ZixUdp_Raw_ParseFailed,
        asyncError(error.ZixUdp_Async_ParseFailed),
    );
    try std.testing.expectEqual(
        Error.ZixUdp_Raw_SocketFailed,
        asyncError(error.ZixUdp_Async_SocketFailed),
    );
    try std.testing.expectEqual(
        Error.ZixUdp_Raw_ReusePortFailed,
        asyncError(error.ZixUdp_Async_ReusePortFailed),
    );
    try std.testing.expectEqual(
        Error.ZixUdp_Raw_BindFailed,
        asyncError(error.ZixUdp_Async_BindFailed),
    );
    try std.testing.expectEqual(
        Error.ZixUdp_Raw_OutOfMemory,
        asyncError(error.ZixUdp_Async_OutOfMemory),
    );
    try std.testing.expectEqual(
        Error.ZixUdp_Raw_RecvFailed,
        asyncError(error.ZixUdp_Async_RecvFailed),
    );
    try std.testing.expectEqual(
        Error.ZixUdp_Raw_SendFailed,
        asyncError(error.ZixUdp_Async_SendFailed),
    );
}

test "zix udp: Raw, init with port zero is PortNotConfigured" {
    try std.testing.expectError(
        Error.ZixUdp_Raw_PortNotConfigured,
        TestServer.init(testConfig(0, null), .{}),
    );
}

test "zix udp: Raw, init keeps the config fields" {
    var config = testConfig(9070, null);
    config.dispatch_model = .EPOLL;
    config.reuse_address = true;
    config.recv_batch = 16;

    var server = try TestServer.init(config, .{});
    defer server.deinit();

    try std.testing.expectEqual(@as(u16, 9070), server.config.port);
    try std.testing.expect(server.config.dispatch_model == .EPOLL);
    try std.testing.expect(server.config.reuse_address);
    try std.testing.expectEqual(@as(usize, 16), server.config.recv_batch);
}

test "zix udp: Raw, init applies the port override with allow_args" {
    if (comptime builtin.target.os.tag == .windows or builtin.target.os.tag == .wasi) {
        return error.SkipZigTest;
    }

    var config = testConfig(9100, null);
    config.allow_args = true;

    const server = try TestServer.init(config, testArgs(&.{ "prog", "--port", "9064" }));

    try std.testing.expectEqual(@as(u16, 9064), server.config.port);
}

test "zix udp: Raw, init ignores args without allow_args" {
    if (comptime builtin.target.os.tag == .windows or builtin.target.os.tag == .wasi) {
        return error.SkipZigTest;
    }

    const server = try TestServer.init(
        testConfig(9100, null),
        testArgs(&.{ "prog", "--port", "9064" }),
    );

    try std.testing.expectEqual(@as(u16, 9100), server.config.port);
}

test "zix udp: Raw, run with IOCP is DispatchModelUnsupported" {
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(9100, &logger);
    config.dispatch_model = .IOCP;

    const server = try TestServer.init(config, .{});

    try std.testing.expectError(Error.ZixUdp_Raw_DispatchModelUnsupported, server.run());
}

test "zix udp: Raw, run with KQUEUE is DispatchModelUnsupported" {
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(9100, &logger);
    config.dispatch_model = .KQUEUE;

    const server = try TestServer.init(config, .{});

    try std.testing.expectError(Error.ZixUdp_Raw_DispatchModelUnsupported, server.run());
}

test "zix udp: Raw, run with EPOLL off Linux is DispatchModelUnsupported" {
    if (comptime IS_LINUX) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(9100, &logger);
    config.dispatch_model = .EPOLL;

    const server = try TestServer.init(config, .{});

    try std.testing.expectError(Error.ZixUdp_Raw_DispatchModelUnsupported, server.run());
}

test "zix udp: Raw, run with a non-IP address is ParseFailed" {
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(9100, &logger);
    config.ip = "not-an-ip";

    const server = try TestServer.init(config, .{});

    try std.testing.expectError(Error.ZixUdp_Raw_ParseFailed, server.run());
}

test "zix udp: Raw, run EPOLL on a non-local address is BindFailed" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(9100, &logger);
    config.ip = "192.0.2.1";
    config.dispatch_model = .EPOLL;
    config.workers = 1;

    const server = try TestServer.init(config, .{});

    try std.testing.expectError(Error.ZixUdp_Raw_BindFailed, server.run());
}

test "zix udp: Raw, run URING on a non-local address is BindFailed" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(9100, &logger);
    config.ip = "192.0.2.1";
    config.dispatch_model = .URING;
    config.workers = 1;

    const server = try TestServer.init(config, .{});

    try std.testing.expectError(Error.ZixUdp_Raw_BindFailed, server.run());
}

test "zix udp: Raw, run without memory is OutOfMemory" {
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(try testFreePort(), &logger);
    config.allocator = std.testing.failing_allocator;

    const server = try TestServer.init(config, .{});

    try std.testing.expectError(Error.ZixUdp_Raw_OutOfMemory, server.run());
}

test "zix udp: Raw, run ASYNC echoes a datagram until canceled" {
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    const server = try EchoServer.init(testConfig(try testFreePort(), &logger), .{});
    var future = try std.testing.io.concurrent(testRun, .{&server});

    const client = try testBind();
    defer client.close(std.testing.io);

    const dest = try std.Io.net.IpAddress.parse("127.0.0.1", server.config.port);
    var out: [64]u8 = undefined;
    var reply: ?[]u8 = null;
    var attempt: usize = 0;
    while (reply == null and attempt < 100) : (attempt += 1) {
        try client.send(std.testing.io, &dest, "ping");

        if (try socket_poll.waitReady(client.handle, socket_poll.READABLE, 50)) {
            reply = (try client.receive(std.testing.io, &out)).data;
        }
    }

    try future.cancel(std.testing.io);

    try std.testing.expectEqualStrings("ping", reply orelse return error.TestNoReply);
}

