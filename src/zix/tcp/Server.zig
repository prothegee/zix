//! ZIX Tcp Server
//!
//! ### file: src/zix/tcp/Server.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Configured raw TCP stream server: init with a per-connection handler or a
//! per-frame callback, then run on the configured dispatch model.
//!
//! ### note:
//!
//! Exactly one of handler or frame_fn is set by init. A per-connection
//! handler on .URING runs on the epoll model, only a FrameFn runs on the ring.
//! config.io is caller-provided and must outlive the server.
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
const FrameFn = @import("frame.zig").FrameFn;
const args_mod = @import("args.zig");
const log = @import("log.zig");
const dispatch_async = @import("dispatch/async.zig");
const dispatch_epoll = @import("dispatch/epoll.zig");
const dispatch_uring = @import("dispatch/uring.zig");
const ignoreSigpipe = @import("../utils/ignore_sigpipe.zig").ignoreSigpipe;

// --------------------------------------------------------- //
// Fields:

config: Config,
/// Per-connection handler, set by init and initArgs.
handler: ?HandlerFn = null,
/// Per-frame callback, set by initFramed and initFramedArgs.
frame_fn: ?FrameFn = null,

const Self = @This();

// --------------------------------------------------------- //
// Private:

const OS = builtin.target.os.tag;

fn asyncError(err: dispatch_async.Error) Error {
    return switch (err) {
        error.ZixTcp_Async_ResolveFailed => Error.ZixTcp_Server_ResolveFailed,
        error.ZixTcp_Async_ListenFailed => Error.ZixTcp_Server_ListenFailed,
    };
}

fn epollError(err: dispatch_epoll.Error) Error {
    return switch (err) {
        error.ZixTcp_Epoll_Unsupported => Error.ZixTcp_Server_Unsupported,
        error.ZixTcp_Epoll_ResolveFailed => Error.ZixTcp_Server_ResolveFailed,
        error.ZixTcp_Epoll_ListenFailed => Error.ZixTcp_Server_ListenFailed,
        error.ZixTcp_Epoll_OutOfMemory => Error.ZixTcp_Server_OutOfMemory,
        error.ZixTcp_Epoll_SpawnFailed => Error.ZixTcp_Server_SpawnFailed,
        error.ZixTcp_Epoll_SetupFailed => Error.ZixTcp_Server_SetupFailed,
    };
}

fn uringError(err: dispatch_uring.Error) Error {
    return switch (err) {
        error.ZixTcp_Uring_Unsupported => Error.ZixTcp_Server_Unsupported,
        error.ZixTcp_Uring_ResolveFailed => Error.ZixTcp_Server_ResolveFailed,
        error.ZixTcp_Uring_ListenFailed => Error.ZixTcp_Server_ListenFailed,
        error.ZixTcp_Uring_OutOfMemory => Error.ZixTcp_Server_OutOfMemory,
        error.ZixTcp_Uring_SpawnFailed => Error.ZixTcp_Server_SpawnFailed,
        error.ZixTcp_Uring_SetupFailed => Error.ZixTcp_Server_SetupFailed,
    };
}

/// Reject a dispatch model this target cannot run, before anything binds.
fn gateDispatchModel(config: Config) Error!void {
    const supported = switch (config.dispatch_model) {
        .ASYNC => true,
        .EPOLL,
        .URING,
        => OS == .linux,
        // Listed one by one, so a new model in the enum fails to compile
        // here until it is given its own arm.
        .IOCP,
        .KQUEUE,
        => false,
    };
    if (supported) return;

    log.logSystem(
        config,
        .ERROR,
        "{s} dispatch is not supported by zix.Tcp on this target, use .ASYNC",
        .{@tagName(config.dispatch_model)},
    );

    return Error.ZixTcp_Server_DispatchModelUnsupported;
}

fn runAsync(self: *const Self) Error!void {
    dispatch_async.run(self.config, self.handler, self.frame_fn) catch |err| switch (err) {
        else => return asyncError(err),
    };
}

fn runEpoll(self: *const Self) Error!void {
    dispatch_epoll.run(self.config, self.handler, self.frame_fn) catch |err| switch (err) {
        else => return epollError(err),
    };
}

/// A FrameFn runs on the ring. A per-connection handler cannot, it runs on
/// the epoll model.
fn runUring(self: *const Self) Error!void {
    const frame_fn = self.frame_fn orelse return self.runEpoll();

    dispatch_uring.run(self.config, frame_fn) catch |err| switch (err) {
        else => return uringError(err),
    };
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// config.port is 0
    ZixTcp_Server_PortNotConfigured,
    /// config.dispatch_model cannot run on this target
    ZixTcp_Server_DispatchModelUnsupported,
    /// E.Q.: error.ZixTcp_Epoll_Unsupported, error.ZixTcp_Uring_Unsupported
    ZixTcp_Server_Unsupported,
    /// E.Q.: error.ZixTcp_Async_ResolveFailed
    ZixTcp_Server_ResolveFailed,
    /// E.Q.: error.ZixTcp_Async_ListenFailed
    ZixTcp_Server_ListenFailed,
    /// E.Q.: error.ZixTcp_Epoll_OutOfMemory, error.ZixTcp_Uring_OutOfMemory
    ZixTcp_Server_OutOfMemory,
    /// E.Q.: error.ZixTcp_Epoll_SpawnFailed, error.ZixTcp_Uring_SpawnFailed
    ZixTcp_Server_SpawnFailed,
    /// E.Q.: error.ZixTcp_Epoll_SetupFailed, error.ZixTcp_Uring_SetupFailed
    ZixTcp_Server_SetupFailed,
};

/// Create a server that runs handler once per accepted connection.
///
/// Usage:
/// ```zig
/// var server = try zix.Tcp.Server.init(zix.Tcp.echoHandler, .{
///     .io = io,
///     .ip = "127.0.0.1",
///     .port = 9043,
///     .dispatch_model = .ASYNC,
/// });
/// defer server.deinit();
///
/// try server.run();
/// ```
///
/// Param:
/// handler - comptime HandlerFn (owns and closes each accepted stream)
/// config - Config (server configuration)
///
/// Return:
/// - Self
/// - Error.ZixTcp_Server_PortNotConfigured when config.port is 0
pub fn init(comptime handler: HandlerFn, config: Config) Error!Self {
    if (config.port == 0) return Error.ZixTcp_Server_PortNotConfigured;

    return .{
        .config = config,
        .handler = handler,
    };
}

/// Like init, with the --ip and --port overrides from args applied.
///
/// Param:
/// handler - comptime HandlerFn (owns and closes each accepted stream)
/// config - Config (base configuration)
/// args - std.process.Args (process arguments)
///
/// Return:
/// - Self
/// - Error.ZixTcp_Server_PortNotConfigured when the final port is 0
pub fn initArgs(comptime handler: HandlerFn, config: Config, args: std.process.Args) Error!Self {
    return init(handler, args_mod.applyServerArgs(config, args));
}

/// Create a server that calls frame_fn once per length-prefixed frame.
///
/// Note:
/// - frame_fn never owns the connection, so it can run on the .URING ring.
///   It replies with zix.Tcp.frameRespond.
///
/// Usage:
/// ```zig
/// fn onFrame(payload: []const u8, fd: std.posix.fd_t) void {
///     zix.Tcp.frameRespond(fd, payload) catch return;
/// }
///
/// var server = try zix.Tcp.Server.initFramed(onFrame, config);
/// defer server.deinit();
///
/// try server.run();
/// ```
///
/// Param:
/// frame_fn - comptime FrameFn (per-frame callback)
/// config - Config (server configuration)
///
/// Return:
/// - Self
/// - Error.ZixTcp_Server_PortNotConfigured when config.port is 0
pub fn initFramed(comptime frame_fn: FrameFn, config: Config) Error!Self {
    if (config.port == 0) return Error.ZixTcp_Server_PortNotConfigured;

    return .{
        .config = config,
        .frame_fn = frame_fn,
    };
}

/// Like initFramed, with the --ip and --port overrides from args applied.
///
/// Param:
/// frame_fn - comptime FrameFn (per-frame callback)
/// config - Config (base configuration)
/// args - std.process.Args (process arguments)
///
/// Return:
/// - Self
/// - Error.ZixTcp_Server_PortNotConfigured when the final port is 0
pub fn initFramedArgs(
    comptime frame_fn: FrameFn,
    config: Config,
    args: std.process.Args,
) Error!Self {
    return initFramed(frame_fn, args_mod.applyServerArgs(config, args));
}

/// No-op: run() releases its listeners and workers itself.
pub fn deinit(self: *Self) void {
    _ = self;
}

/// Listen and serve on config.dispatch_model.
///
/// Return:
/// - void when the dispatch model stops cleanly
/// - Error.ZixTcp_Server_DispatchModelUnsupported when the model cannot run here
/// - Error.ZixTcp_Server_ResolveFailed when config.ip is not an IP address
/// - Error.ZixTcp_Server_ListenFailed when bind or listen fails
/// - Error.ZixTcp_Server_OutOfMemory, SpawnFailed, or SetupFailed when the
///   .EPOLL or .URING workers cannot start
pub fn run(self: *const Self) Error!void {
    try gateDispatchModel(self.config);

    ignoreSigpipe();

    return switch (self.config.dispatch_model) {
        .ASYNC => self.runAsync(),
        .EPOLL => if (comptime OS == .linux)
            self.runEpoll()
        else
            Error.ZixTcp_Server_DispatchModelUnsupported,
        .URING => if (comptime OS == .linux)
            self.runUring()
        else
            Error.ZixTcp_Server_DispatchModelUnsupported,
        .IOCP,
        .KQUEUE,
        => Error.ZixTcp_Server_DispatchModelUnsupported,
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const DispatchModel = @import("../shared/dispatch.zig").Model;
const Logger = @import("../logger/Logger.zig");
const frame = @import("frame.zig");
const echoHandler = @import("handler.zig").echoHandler;

const linux_only = OS == .linux;

fn mockHandler(stream: std.Io.net.Stream, io: std.Io) void {
    stream.close(io);
}

fn mockFrame(_: []const u8, _: std.posix.fd_t) void {}

/// Reply to every frame with the same payload.
fn testEchoFrame(payload: []const u8, fd: std.posix.fd_t) void {
    frame.frameRespond(fd, payload) catch |err| switch (err) {
        // The test client reads the reply, a failure shows up there.
        else => {},
    };
}

fn testConfig(model: DispatchModel, port: u16) Config {
    return .{
        .io = std.testing.io,
        .ip = "127.0.0.1",
        .port = port,
        .dispatch_model = model,
    };
}

fn testArgs(comptime vector: []const [*:0]const u8) std.process.Args {
    return .{
        .vector = vector,
    };
}

/// A loopback port that was free a moment ago.
fn testFreePort() !u16 {
    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var probe = try address.listen(std.testing.io, .{});
    defer probe.deinit(std.testing.io);

    return probe.socket.address.getPort();
}

/// Connect to 127.0.0.1:port, retrying while the server is still starting.
fn testConnect(port: u16) !std.Io.net.Stream {
    const address = try std.Io.net.IpAddress.parse("127.0.0.1", port);

    var attempt: usize = 0;
    while (attempt < 200) : (attempt += 1) {
        if (address.connect(std.testing.io, .{ .mode = .stream })) |stream| {
            return stream;
        } else |err| switch (err) {
            error.ConnectionRefused => try std.testing.io.sleep(.fromMilliseconds(5), .awake),
            else => return err,
        }
    }

    return error.TestConnectTimedOut;
}

/// Send one frame and read the reply.
fn testRoundtrip(client: std.Io.net.Stream, payload: []const u8, out: []u8) ![]u8 {
    var write_buf: [64]u8 = undefined;
    var stream_writer = client.writer(std.testing.io, &write_buf);
    try frame.writeFrame(&stream_writer.interface, payload);

    var read_buf: [64]u8 = undefined;
    var stream_reader = client.reader(std.testing.io, &read_buf);

    return frame.readFrame(&stream_reader.interface, out);
}

test "zix tcp: Server, init with port zero is PortNotConfigured" {
    try std.testing.expectError(
        Error.ZixTcp_Server_PortNotConfigured,
        Self.init(echoHandler, testConfig(.ASYNC, 0)),
    );
}

test "zix tcp: Server, init stores the config" {
    var config = testConfig(.EPOLL, 9300);
    config.workers = 3;
    config.recv_timeout_ms = 5000;

    const server = try Self.init(echoHandler, config);

    try std.testing.expectEqual(DispatchModel.EPOLL, server.config.dispatch_model);
    try std.testing.expectEqual(@as(usize, 3), server.config.workers);
    try std.testing.expectEqual(@as(u32, 5000), server.config.recv_timeout_ms);
}

test "zix tcp: Server, init sets the handler only" {
    const server = try Self.init(mockHandler, testConfig(.ASYNC, 9300));

    try std.testing.expect(server.handler.? == &mockHandler);
    try std.testing.expectEqual(@as(?FrameFn, null), server.frame_fn);
}

test "zix tcp: Server, initFramed sets the frame callback only" {
    const server = try Self.initFramed(mockFrame, testConfig(.URING, 9300));

    try std.testing.expect(server.frame_fn.? == &mockFrame);
    try std.testing.expectEqual(@as(?HandlerFn, null), server.handler);
}

test "zix tcp: Server, initFramed with port zero is PortNotConfigured" {
    try std.testing.expectError(
        Error.ZixTcp_Server_PortNotConfigured,
        Self.initFramed(mockFrame, testConfig(.ASYNC, 0)),
    );
}

test "zix tcp: Server, initArgs applies the port override" {
    if (comptime OS == .windows or OS == .wasi) return error.SkipZigTest;

    const server = try Self.initArgs(
        echoHandler,
        testConfig(.ASYNC, 9300),
        testArgs(&.{ "prog", "--port", "9043" }),
    );

    try std.testing.expectEqual(@as(u16, 9043), server.config.port);
}

test "zix tcp: Server, initArgs with a port override of 0 is PortNotConfigured" {
    if (comptime OS == .windows or OS == .wasi) return error.SkipZigTest;

    const result = Self.initArgs(
        echoHandler,
        testConfig(.ASYNC, 9300),
        testArgs(&.{ "prog", "--port", "0" }),
    );

    try std.testing.expectError(Error.ZixTcp_Server_PortNotConfigured, result);
}

test "zix tcp: Server, initFramedArgs applies the ip override" {
    if (comptime OS == .windows or OS == .wasi) return error.SkipZigTest;

    const server = try Self.initFramedArgs(
        mockFrame,
        testConfig(.ASYNC, 9300),
        testArgs(&.{ "prog", "--ip", "0.0.0.0" }),
    );

    try std.testing.expectEqualStrings("0.0.0.0", server.config.ip);
    try std.testing.expect(server.frame_fn.? == &mockFrame);
}

test "zix tcp: Server, deinit is safe" {
    var server = try Self.init(echoHandler, testConfig(.ASYNC, 9300));

    server.deinit();
}

test "zix tcp: Server, gateDispatchModel accepts ASYNC" {
    try gateDispatchModel(testConfig(.ASYNC, 9300));
}

test "zix tcp: Server, gateDispatchModel accepts EPOLL and URING on Linux" {
    if (comptime !linux_only) return error.SkipZigTest;

    try gateDispatchModel(testConfig(.EPOLL, 9300));
    try gateDispatchModel(testConfig(.URING, 9300));
}

test "zix tcp: Server, gateDispatchModel rejects IOCP" {
    // Console off: the expected error line must not reach std.log.err.
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(.IOCP, 9300);
    config.logger = &logger;

    try std.testing.expectError(
        Error.ZixTcp_Server_DispatchModelUnsupported,
        gateDispatchModel(config),
    );
}

test "zix tcp: Server, gateDispatchModel rejects KQUEUE" {
    // Console off: the expected error line must not reach std.log.err.
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(.KQUEUE, 9300);
    config.logger = &logger;

    try std.testing.expectError(
        Error.ZixTcp_Server_DispatchModelUnsupported,
        gateDispatchModel(config),
    );
}

test "zix tcp: Server, run with KQUEUE is DispatchModelUnsupported" {
    // Console off: the expected error line must not reach std.log.err.
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(.KQUEUE, 9300);
    config.logger = &logger;

    const server = try Self.init(echoHandler, config);

    try std.testing.expectError(Error.ZixTcp_Server_DispatchModelUnsupported, server.run());
}

test "zix tcp: Server, run with a non-IP address is ResolveFailed on every model" {
    if (comptime !linux_only) return error.SkipZigTest;

    // Console off: the expected error lines must not reach std.log.err.
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    const models = [_]DispatchModel{ .ASYNC, .EPOLL, .URING };
    for (models) |model| {
        var config = testConfig(model, 9300);
        config.ip = "not-an-ip";
        config.logger = &logger;

        const per_conn = try Self.init(echoHandler, config);
        const framed = try Self.initFramed(mockFrame, config);

        try std.testing.expectError(Error.ZixTcp_Server_ResolveFailed, per_conn.run());
        try std.testing.expectError(Error.ZixTcp_Server_ResolveFailed, framed.run());
    }
}

test "zix tcp: Server, run on a non-local address is ListenFailed" {
    if (comptime !linux_only) return error.SkipZigTest;

    // Console off: the expected error line must not reach std.log.err.
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(.ASYNC, 9300);
    config.ip = "192.0.2.1";
    config.logger = &logger;

    const server = try Self.init(echoHandler, config);

    try std.testing.expectError(Error.ZixTcp_Server_ListenFailed, server.run());
}

test "zix tcp: Server, run on ASYNC echoes a frame" {
    if (comptime !linux_only) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(.ASYNC, try testFreePort());
    config.logger = &logger;

    const server = try Self.init(echoHandler, config);
    var future = try std.testing.io.concurrent(run, .{&server});

    const client = try testConnect(config.port);

    var out: [16]u8 = undefined;
    const reply = testRoundtrip(client, "ping", &out);

    client.close(std.testing.io);
    try future.cancel(std.testing.io);

    try std.testing.expectEqualStrings("ping", try reply);
}

test "zix tcp: Server, run framed on ASYNC replies through frame_fn" {
    if (comptime !linux_only) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(.ASYNC, try testFreePort());
    config.logger = &logger;

    const server = try Self.initFramed(testEchoFrame, config);
    var future = try std.testing.io.concurrent(run, .{&server});

    const client = try testConnect(config.port);

    var out: [16]u8 = undefined;
    const reply = testRoundtrip(client, "frame", &out);

    client.close(std.testing.io);
    try future.cancel(std.testing.io);

    try std.testing.expectEqualStrings("frame", try reply);
}

test "zix tcp: Server, asyncError maps with the same condition" {
    try std.testing.expectEqual(
        Error.ZixTcp_Server_ResolveFailed,
        asyncError(error.ZixTcp_Async_ResolveFailed),
    );
    try std.testing.expectEqual(
        Error.ZixTcp_Server_ListenFailed,
        asyncError(error.ZixTcp_Async_ListenFailed),
    );
}

test "zix tcp: Server, epollError maps with the same condition" {
    const cases = [_]struct { dispatch_epoll.Error, Error }{
        .{ error.ZixTcp_Epoll_Unsupported, Error.ZixTcp_Server_Unsupported },
        .{ error.ZixTcp_Epoll_ResolveFailed, Error.ZixTcp_Server_ResolveFailed },
        .{ error.ZixTcp_Epoll_ListenFailed, Error.ZixTcp_Server_ListenFailed },
        .{ error.ZixTcp_Epoll_OutOfMemory, Error.ZixTcp_Server_OutOfMemory },
        .{ error.ZixTcp_Epoll_SpawnFailed, Error.ZixTcp_Server_SpawnFailed },
        .{ error.ZixTcp_Epoll_SetupFailed, Error.ZixTcp_Server_SetupFailed },
    };

    for (cases) |case| try std.testing.expectEqual(case[1], epollError(case[0]));
}

test "zix tcp: Server, uringError maps with the same condition" {
    const cases = [_]struct { dispatch_uring.Error, Error }{
        .{ error.ZixTcp_Uring_Unsupported, Error.ZixTcp_Server_Unsupported },
        .{ error.ZixTcp_Uring_ResolveFailed, Error.ZixTcp_Server_ResolveFailed },
        .{ error.ZixTcp_Uring_ListenFailed, Error.ZixTcp_Server_ListenFailed },
        .{ error.ZixTcp_Uring_OutOfMemory, Error.ZixTcp_Server_OutOfMemory },
        .{ error.ZixTcp_Uring_SpawnFailed, Error.ZixTcp_Server_SpawnFailed },
        .{ error.ZixTcp_Uring_SetupFailed, Error.ZixTcp_Server_SetupFailed },
    };

    for (cases) |case| try std.testing.expectEqual(case[1], uringError(case[0]));
}

