//! ZIX fix Server
//!
//! ### file: src/zix/tcp/fix/Server.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! FIX 4.x session server: init with an optional application handler, then
//! run on the configured dispatch model.
//!
//! ### note:
//!
//! A null handler echoes every application message. Session messages are
//! always answered by the engine. config.io is caller-provided and must
//! outlive the server.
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
const ServeOpts = @import("ServeOpts.zig");
const HandlerFn = @import("handler.zig").HandlerFn;
const log = @import("log.zig");
const dispatch_async = @import("dispatch/async.zig");
const dispatch_epoll = @import("dispatch/epoll.zig");
const dispatch_uring = @import("dispatch/uring.zig");
const ignoreSigpipe = @import("../../utils/ignore_sigpipe.zig").ignoreSigpipe;

// --------------------------------------------------------- //
// Fields:

config: Config,
/// Application handler, e.g. zix.Fix.Router(...).dispatch. Null echoes.
handler: ?HandlerFn = null,

const Self = @This();

// --------------------------------------------------------- //
// Private:

const OS = builtin.target.os.tag;

fn asyncError(err: dispatch_async.Error) Error {
    return switch (err) {
        error.ZixFix_Async_ResolveFailed => Error.ZixFix_Server_ResolveFailed,
        error.ZixFix_Async_ListenFailed => Error.ZixFix_Server_ListenFailed,
    };
}

fn epollError(err: dispatch_epoll.Error) Error {
    return switch (err) {
        error.ZixFix_Epoll_Unsupported => Error.ZixFix_Server_Unsupported,
        error.ZixFix_Epoll_ResolveFailed => Error.ZixFix_Server_ResolveFailed,
        error.ZixFix_Epoll_ListenFailed => Error.ZixFix_Server_ListenFailed,
        error.ZixFix_Epoll_OutOfMemory => Error.ZixFix_Server_OutOfMemory,
        error.ZixFix_Epoll_SpawnFailed => Error.ZixFix_Server_SpawnFailed,
        error.ZixFix_Epoll_SetupFailed => Error.ZixFix_Server_SetupFailed,
    };
}

fn uringError(err: dispatch_uring.Error) Error {
    return switch (err) {
        error.ZixFix_Uring_Unsupported => Error.ZixFix_Server_Unsupported,
        error.ZixFix_Uring_ResolveFailed => Error.ZixFix_Server_ResolveFailed,
        error.ZixFix_Uring_ListenFailed => Error.ZixFix_Server_ListenFailed,
        error.ZixFix_Uring_OutOfMemory => Error.ZixFix_Server_OutOfMemory,
        error.ZixFix_Uring_SpawnFailed => Error.ZixFix_Server_SpawnFailed,
        error.ZixFix_Uring_SetupFailed => Error.ZixFix_Server_SetupFailed,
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
        "{s} dispatch is not supported by zix.Fix on this target, use .ASYNC",
        .{@tagName(config.dispatch_model)},
    );

    return Error.ZixFix_Server_DispatchModelUnsupported;
}

/// The per-connection knobs copied from the server config.
fn serveOpts(self: *const Self) ServeOpts {
    return .{
        .logger = self.config.logger,
        .default_heartbeat_secs = self.config.default_heartbeat_secs,
        .heartbeat_timeout_ms = self.config.heartbeat_timeout_ms,
        .conn_timeout_ms = self.config.conn_timeout_ms,
        .handler_timeout_ms = self.config.handler_timeout_ms,
        .handler = self.handler,
    };
}

fn runAsync(self: *const Self) Error!void {
    dispatch_async.run(self.config, self.serveOpts()) catch |err| switch (err) {
        else => return asyncError(err),
    };
}

fn runEpoll(self: *const Self) Error!void {
    dispatch_epoll.run(self.config, self.serveOpts()) catch |err| switch (err) {
        else => return epollError(err),
    };
}

fn runUring(self: *const Self) Error!void {
    dispatch_uring.run(self.config, self.serveOpts()) catch |err| switch (err) {
        else => return uringError(err),
    };
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// config.port is 0
    ZixFix_Server_PortNotConfigured,
    /// config.dispatch_model cannot run on this target
    ZixFix_Server_DispatchModelUnsupported,
    /// E.Q.: error.ZixFix_Epoll_Unsupported, error.ZixFix_Uring_Unsupported
    ZixFix_Server_Unsupported,
    /// E.Q.: error.ZixFix_Async_ResolveFailed, error.ZixFix_Epoll_ResolveFailed,
    /// error.ZixFix_Uring_ResolveFailed
    ZixFix_Server_ResolveFailed,
    /// E.Q.: error.ZixFix_Async_ListenFailed, error.ZixFix_Epoll_ListenFailed,
    /// error.ZixFix_Uring_ListenFailed
    ZixFix_Server_ListenFailed,
    /// E.Q.: error.ZixFix_Epoll_OutOfMemory, error.ZixFix_Uring_OutOfMemory
    ZixFix_Server_OutOfMemory,
    /// E.Q.: error.ZixFix_Epoll_SpawnFailed, error.ZixFix_Uring_SpawnFailed
    ZixFix_Server_SpawnFailed,
    /// E.Q.: error.ZixFix_Epoll_SetupFailed, error.ZixFix_Uring_SetupFailed
    ZixFix_Server_SetupFailed,
};

/// Create a FIX server.
///
/// Usage:
/// ```zig
/// const router = zix.Fix.Router(&[_]zix.Fix.Route{
///     .{
///         .msg_type = zix.Fix.MsgType.NewOrderSingle,
///         .handler = handleOrder,
///     },
/// });
///
/// var server = try zix.Fix.Server.init(router.dispatch, .{
///     .io = io,
///     .ip = "0.0.0.0",
///     .port = 9053,
///     .comp_id = "SRV",
///     .dispatch_model = .ASYNC,
/// });
/// defer server.deinit();
///
/// try server.run();
/// ```
///
/// Param:
/// handler - ?HandlerFn (application handler, null echoes)
/// config - Config (server configuration)
///
/// Return:
/// - Self
/// - Error.ZixFix_Server_PortNotConfigured when config.port is 0
pub fn init(handler: ?HandlerFn, config: Config) Error!Self {
    if (config.port == 0) return Error.ZixFix_Server_PortNotConfigured;

    return .{
        .config = config,
        .handler = handler,
    };
}

/// No-op: run() releases its listeners and workers itself.
pub fn deinit(self: *Self) void {
    _ = self;
}

/// Listen and serve FIX sessions on config.dispatch_model.
///
/// Return:
/// - void when the dispatch model stops cleanly
/// - Error.ZixFix_Server_DispatchModelUnsupported when the model cannot run here
/// - Error.ZixFix_Server_ResolveFailed when config.ip is not an IP address
/// - Error.ZixFix_Server_ListenFailed when bind or listen fails
/// - Error.ZixFix_Server_OutOfMemory, SpawnFailed, or SetupFailed when the
///   .EPOLL or .URING workers cannot start
pub fn run(self: *const Self) Error!void {
    try gateDispatchModel(self.config);

    ignoreSigpipe();

    return switch (self.config.dispatch_model) {
        .ASYNC => self.runAsync(),
        .EPOLL => if (comptime OS == .linux)
            self.runEpoll()
        else
            Error.ZixFix_Server_DispatchModelUnsupported,
        .URING => if (comptime OS == .linux)
            self.runUring()
        else
            Error.ZixFix_Server_DispatchModelUnsupported,
        .IOCP,
        .KQUEUE,
        => Error.ZixFix_Server_DispatchModelUnsupported,
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const DispatchModel = @import("../../shared/dispatch.zig").Model;
const Logger = @import("../../logger/Logger.zig");
const wire = @import("wire.zig");
const builder = @import("builder.zig");
const parser = @import("parser.zig");
const msg_type = @import("msg_type.zig");
const router = @import("router.zig");
const Field = @import("Field.zig");
const BuildField = @import("BuildField.zig");
const Request = @import("Request.zig");
const Response = @import("Response.zig");
const Context = @import("Context.zig");

const linux_only = OS == .linux;

fn testConfig(model: DispatchModel, port: u16) Config {
    return .{
        .io = std.testing.io,
        .ip = "127.0.0.1",
        .port = port,
        .comp_id = "ZIX",
        .dispatch_model = model,
    };
}

fn testOrder(req: *Request, res: *Response, _: *Context) anyerror!void {
    const extra = [_]BuildField{
        .{
            .tag = .ClOrdID,
            .value = req.getField(.ClOrdID) orelse "",
        },
        .{
            .tag = .ExecType,
            .value = "0",
        },
    };

    try res.sendMessage(msg_type.ExecutionReport, &extra);
}

const test_router = router.Router(&[_]router.Route{
    .{
        .msg_type = msg_type.NewOrderSingle,
        .handler = testOrder,
        .timeout_ms = 500,
    },
});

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

/// Send bytes over a new connection, read until the server closes.
fn testExchange(port: u16, bytes: []const u8, out: []u8) ![]const u8 {
    const client = try testConnect(port);
    defer client.close(std.testing.io);

    var write_buf: [256]u8 = undefined;
    var stream_writer = client.writer(std.testing.io, &write_buf);
    try stream_writer.interface.writeAll(bytes);
    try stream_writer.interface.flush();

    var stream_reader = client.reader(std.testing.io, out);
    const reader = &stream_reader.interface;
    while (true) {
        reader.fillMore() catch |err| switch (err) {
            error.EndOfStream => break,
            else => return err,
        };
    }

    return reader.buffered();
}

/// MsgType of every message in bytes, in order, joined by ','.
fn testTypes(bytes: []const u8, out: []u8) ![]const u8 {
    var len: usize = 0;
    var rest = bytes;
    while (parser.findMessageEnd(rest)) |end| {
        var fields: [wire.MAX_FIELDS]Field = undefined;
        const count = try parser.parseFields(rest[0..end], &fields);
        const msgtype = parser.getField(fields[0..count], .MsgType).?;
        if (len > 0) {
            out[len] = ',';
            len += 1;
        }
        @memcpy(out[len..][0..msgtype.len], msgtype);
        len += msgtype.len;
        rest = rest[end..];
    }

    return out[0..len];
}

/// Append one client message to buf at len, return the new length.
fn testAppend(
    buf: []u8,
    len: usize,
    seq: u32,
    msgtype: []const u8,
    extra: []const BuildField,
) !usize {
    return len + try builder.buildMessage(buf[len..], "CLIENT", "ZIX", seq, msgtype, extra);
}

test "zix fix: Server, init with port 0 is PortNotConfigured" {
    try std.testing.expectError(
        Error.ZixFix_Server_PortNotConfigured,
        Self.init(null, testConfig(.ASYNC, 0)),
    );
}

test "zix fix: Server, init keeps the config" {
    const server = try Self.init(null, testConfig(.EPOLL, 9048));

    try std.testing.expectEqual(@as(u16, 9048), server.config.port);
    try std.testing.expectEqual(DispatchModel.EPOLL, server.config.dispatch_model);
    try std.testing.expectEqualStrings("ZIX", server.config.comp_id);
}

test "zix fix: Server, init keeps the handler" {
    const server = try Self.init(test_router.dispatch, testConfig(.ASYNC, 9048));

    try std.testing.expect(server.handler != null);
}

test "zix fix: Server, init without a handler echoes" {
    const server = try Self.init(null, testConfig(.ASYNC, 9048));

    try std.testing.expect(server.handler == null);
}

test "zix fix: Server, deinit is safe" {
    var server = try Self.init(null, testConfig(.ASYNC, 9048));

    server.deinit();
}

test "zix fix: Server, serveOpts copies the session knobs" {
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(.ASYNC, 9048);
    config.default_heartbeat_secs = 45;
    config.heartbeat_timeout_ms = 1000;
    config.conn_timeout_ms = 2000;
    config.handler_timeout_ms = 300;
    config.logger = &logger;
    const server = try Self.init(test_router.dispatch, config);

    const opts = server.serveOpts();

    try std.testing.expectEqual(@as(u32, 45), opts.default_heartbeat_secs);
    try std.testing.expectEqual(@as(u32, 1000), opts.heartbeat_timeout_ms);
    try std.testing.expectEqual(@as(u32, 2000), opts.conn_timeout_ms);
    try std.testing.expectEqual(@as(u32, 300), opts.handler_timeout_ms);
    try std.testing.expect(opts.logger == &logger);
    try std.testing.expect(opts.handler != null);
}

test "zix fix: Server, run with IOCP is DispatchModelUnsupported" {
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(.IOCP, 9048);
    config.logger = &logger;
    const server = try Self.init(null, config);

    try std.testing.expectError(Error.ZixFix_Server_DispatchModelUnsupported, server.run());
}

test "zix fix: Server, run with KQUEUE is DispatchModelUnsupported" {
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(.KQUEUE, 9048);
    config.logger = &logger;
    const server = try Self.init(null, config);

    try std.testing.expectError(Error.ZixFix_Server_DispatchModelUnsupported, server.run());
}

test "zix fix: Server, run with EPOLL off Linux is DispatchModelUnsupported" {
    if (comptime linux_only) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(.EPOLL, 9048);
    config.logger = &logger;
    const server = try Self.init(null, config);

    try std.testing.expectError(Error.ZixFix_Server_DispatchModelUnsupported, server.run());
}

test "zix fix: Server, run with a non-IP address is ResolveFailed on every model" {
    if (comptime !linux_only) return error.SkipZigTest;

    // Console off: the expected error lines must not reach std.log.err.
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    const models = [_]DispatchModel{
        .ASYNC,
        .EPOLL,
        .URING,
    };
    for (models) |model| {
        var config = testConfig(model, 9048);
        config.ip = "not-an-ip";
        config.logger = &logger;
        const server = try Self.init(null, config);

        try std.testing.expectError(Error.ZixFix_Server_ResolveFailed, server.run());
    }
}

test "zix fix: Server, run on a non-local address is ListenFailed" {
    if (comptime !linux_only) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(.ASYNC, 9048);
    config.ip = "192.0.2.1";
    config.logger = &logger;
    const server = try Self.init(null, config);

    try std.testing.expectError(Error.ZixFix_Server_ListenFailed, server.run());
}

test "zix fix: Server, errors map with the same condition" {
    try std.testing.expectEqual(
        Error.ZixFix_Server_ListenFailed,
        asyncError(error.ZixFix_Async_ListenFailed),
    );
    try std.testing.expectEqual(
        Error.ZixFix_Server_SetupFailed,
        epollError(error.ZixFix_Epoll_SetupFailed),
    );
    try std.testing.expectEqual(
        Error.ZixFix_Server_Unsupported,
        uringError(error.ZixFix_Uring_Unsupported),
    );
}

test "zix fix: Server, ASYNC session loopback Logon echo Logout" {
    if (comptime !linux_only) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(.ASYNC, try testFreePort());
    config.logger = &logger;
    const server = try Self.init(null, config);
    var future = try std.testing.io.concurrent(run, .{&server});

    const symbol = [_]BuildField{
        .{
            .tag = .Symbol,
            .value = "MSFT",
        },
    };
    var msg: [wire.MAX_MSG_SIZE]u8 = undefined;
    var len = try testAppend(&msg, 0, 1, msg_type.Logon, &.{});
    len = try testAppend(&msg, len, 2, msg_type.Quote, &symbol);
    len = try testAppend(&msg, len, 3, msg_type.Logout, &.{});

    var out: [wire.MAX_MSG_SIZE]u8 = undefined;
    const got = testExchange(config.port, msg[0..len], &out);

    try future.cancel(std.testing.io);

    const bytes = try got;
    var types: [64]u8 = undefined;
    try std.testing.expectEqualStrings("A,S,5", try testTypes(bytes, &types));
    try std.testing.expect(std.mem.indexOf(u8, bytes, "55=MSFT\x01") != null);
}

test "zix fix: Server, ASYNC trading loopback answers NewOrderSingle" {
    if (comptime !linux_only) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(.ASYNC, try testFreePort());
    config.logger = &logger;
    config.handler_timeout_ms = 200;
    const server = try Self.init(test_router.dispatch, config);
    var future = try std.testing.io.concurrent(run, .{&server});

    const order = [_]BuildField{
        .{
            .tag = .ClOrdID,
            .value = "ORD-1",
        },
    };
    var msg: [wire.MAX_MSG_SIZE]u8 = undefined;
    var len = try testAppend(&msg, 0, 1, msg_type.Logon, &.{});
    len = try testAppend(&msg, len, 2, msg_type.NewOrderSingle, &order);
    len = try testAppend(&msg, len, 3, msg_type.Logout, &.{});

    var out: [wire.MAX_MSG_SIZE]u8 = undefined;
    const got = testExchange(config.port, msg[0..len], &out);

    try future.cancel(std.testing.io);

    const bytes = try got;
    var types: [64]u8 = undefined;
    try std.testing.expectEqualStrings("A,8,5", try testTypes(bytes, &types));
    try std.testing.expect(std.mem.indexOf(u8, bytes, "11=ORD-1\x01") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "150=0\x01") != null);
}

test "zix fix: Server, ASYNC malformed checksum closes the connection" {
    if (comptime !linux_only) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(.ASYNC, try testFreePort());
    config.logger = &logger;
    const server = try Self.init(null, config);
    var future = try std.testing.io.concurrent(run, .{&server});

    var msg: [wire.MAX_MSG_SIZE]u8 = undefined;
    var len = try testAppend(&msg, 0, 1, msg_type.Logon, &.{});
    const bad = "8=FIX.4.2\x019=5\x0135=0\x0110=000\x01";
    @memcpy(msg[len..][0..bad.len], bad);
    len += bad.len;
    len = try testAppend(&msg, len, 3, msg_type.Heartbeat, &.{});

    var out: [wire.MAX_MSG_SIZE]u8 = undefined;
    const got = testExchange(config.port, msg[0..len], &out);

    try future.cancel(std.testing.io);

    var types: [64]u8 = undefined;
    try std.testing.expectEqualStrings("A", try testTypes(try got, &types));
}

test "zix fix: Server, ASYNC no message end within the buffer closes the connection" {
    if (comptime !linux_only) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(.ASYNC, try testFreePort());
    config.logger = &logger;
    const server = try Self.init(null, config);
    var future = try std.testing.io.concurrent(run, .{&server});

    const junk: [wire.MAX_MSG_SIZE * 2]u8 = @splat('x');
    var out: [wire.MAX_MSG_SIZE]u8 = undefined;
    const got = testExchange(config.port, &junk, &out);

    try future.cancel(std.testing.io);

    try std.testing.expectEqual(@as(usize, 0), (try got).len);
}

