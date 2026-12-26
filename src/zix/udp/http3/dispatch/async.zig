//! ZIX Http3 dispatch async model
//!
//! ### file: src/zix/udp/http3/dispatch/async.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! .ASYNC model: one worker on the calling thread. Linux batches with recvmmsg
//! and sendmmsg, other targets take one datagram per std.Io receive.
//!
//! ### note:
//!
//! The Linux loop wakes every IDLE_WAKE_MS with no connection and every
//! BUSY_WAKE_MS with one, so a cancel of config.io and the PTO and idle sweep
//! run without traffic.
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
const linux = std.os.linux;
const Config = @import("../Config.zig");
const RecvBatch = @import("../../datagram/RecvBatch.zig");
const SendBatch = @import("../../datagram/SendBatch.zig");
const WorkerState = @import("WorkerState.zig");
const address = @import("../../datagram/address.zig");
const gso = @import("../../datagram/gso.zig");
const handler_mod = @import("../handler.zig");
const log = @import("../log.zig");
const maintenance = @import("../serve/maintenance.zig");
const recovery = @import("../quic/recovery.zig");
const respond = @import("../serve/respond.zig");
const serve = @import("../serve/serve.zig");
const socket = @import("../../datagram/socket.zig");

const HandlerFn = handler_mod.HandlerFn;

// --------------------------------------------------------- //
// Private:

const IS_LINUX = builtin.target.os.tag == .linux;

/// Receive timeout while no connection is open, so a cancel of config.io is
/// seen without traffic.
const IDLE_WAKE_MS: u32 = 250;

/// Receive timeout while a connection is open: the maintenance interval, so a
/// PTO or an idle sweep fires without traffic.
const BUSY_WAKE_MS: u32 = @intCast(maintenance.MAINTENANCE_INTERVAL_US / std.time.us_per_ms);

const SO_BUSY_POLL: u32 = 46;

const NO_SOCKET: std.posix.socket_t = if (builtin.target.os.tag == .windows)
    std.os.windows.INVALID_HANDLE_VALUE
else
    -1;

/// Open the worker state, translated into this module's set.
fn openState(config: Config) Error!WorkerState {
    return WorkerState.open(config) catch |err| switch (err) {
        error.ZixHttp3_WorkerState_OutOfMemory => Error.ZixHttp3_Async_OutOfMemory,
    };
}

/// Allocate the send batch, translated into this module's set.
fn openSendBatch(config: Config) Error!SendBatch {
    return SendBatch.init(
        config.allocator,
        config.send_batch,
        serve.sendBufBytes(config),
    ) catch |err| switch (err) {
        error.ZixUdp_SendBatch_OutOfMemory,
        error.ZixUdp_SendBatch_SendFailed,
        => Error.ZixHttp3_Async_OutOfMemory,
    };
}

fn setBusyPoll(fd: std.posix.socket_t, us: u32) void {
    if (comptime !IS_LINUX) return;
    if (us == 0) return;

    const value: c_int = @intCast(@min(us, std.math.maxInt(c_int)));
    std.posix.setsockopt(
        fd,
        linux.SOL.SOCKET,
        SO_BUSY_POLL,
        std.mem.asBytes(&value),
    ) catch |err| switch (err) {
        // Best effort: a kernel without SO_BUSY_POLL keeps sleeping normally.
        else => {},
    };
}

fn setRecvTimeout(fd: std.posix.socket_t, ms: u32) void {
    if (comptime !IS_LINUX) return;

    const timeout: std.posix.timeval = .{
        .sec = @intCast(ms / 1000),
        .usec = @intCast((ms % 1000) * 1000),
    };
    std.posix.setsockopt(
        fd,
        linux.SOL.SOCKET,
        linux.SO.RCVTIMEO,
        std.mem.asBytes(&timeout),
    ) catch |err| switch (err) {
        // Best effort: without it the loop sees a cancel at the next datagram.
        else => {},
    };
}

fn openSocket(config: Config) Error!std.posix.socket_t {
    return socket.open(config.ip, config.port, false) catch |err| switch (err) {
        error.ZixUdp_Socket_ParseFailed => {
            log.logSystem(config, .ERROR, "the address is not usable: {s}", .{config.ip});

            return Error.ZixHttp3_Async_ResolveFailed;
        },
        error.ZixUdp_Socket_SocketFailed,
        error.ZixUdp_Socket_ReusePortFailed,
        error.ZixUdp_Socket_BindFailed,
        => {
            log.logSystem(
                config,
                .ERROR,
                "bind failed on {s}:{d} ({s})",
                .{
                    config.ip,
                    config.port,
                    @errorName(err),
                },
            );

            return Error.ZixHttp3_Async_BindFailed;
        },
    };
}

/// Flush the replies of one wake. A failed flush drops the batch, loss
/// recovery resends the stream bytes.
fn flushReplies(config: Config, tx: *SendBatch, fd: std.posix.socket_t) void {
    tx.flush(fd) catch |err| switch (err) {
        error.ZixUdp_SendBatch_SendFailed,
        error.ZixUdp_SendBatch_OutOfMemory,
        => {
            log.logSystem(config, .WARN, "send error: {s}", .{@errorName(err)});
            tx.reset();
        },
    };
}

/// Run the maintenance sweep when its interval passed.
fn sweepDue(
    state: *WorkerState,
    tx: *SendBatch,
    fd: std.posix.socket_t,
    config: Config,
    last_sweep_us: *u64,
) void {
    const now_us = recovery.nowUs();
    if (now_us -| last_sweep_us.* < maintenance.MAINTENANCE_INTERVAL_US) return;

    maintenance.sweepMaintenance(state.table, tx, fd, config, now_us);
    last_sweep_us.* = now_us;
}

fn runBatched(handler: HandlerFn, config: Config) Error!void {
    const fd = try openSocket(config);
    defer socket.close(fd);

    log.logSystem(
        config,
        .INFO,
        "listening on {s}:{d} (single worker)",
        .{
            config.ip,
            config.port,
        },
    );

    setBusyPoll(fd, config.busy_poll_us);
    socket.setSocketBuffers(fd, config.socket_rcvbuf, config.socket_sndbuf);
    setRecvTimeout(fd, IDLE_WAKE_MS);

    var rx = RecvBatch.init(
        config.allocator,
        config.recv_batch,
        config.max_recv_buf,
    ) catch |err| switch (err) {
        error.ZixUdp_RecvBatch_OutOfMemory,
        error.ZixUdp_RecvBatch_RecvFailed,
        => return Error.ZixHttp3_Async_OutOfMemory,
    };
    defer rx.deinit();

    var state = try openState(config);
    defer state.close(config);

    var tx = try openSendBatch(config);
    defer tx.deinit();

    tx.gso = config.gso_enabled and gso.probe(fd);

    var idle = true;
    var last_sweep_us = recovery.nowUs();
    while (true) {
        config.io.checkCancel() catch |err| switch (err) {
            error.Canceled => break,
        };

        const now_idle = state.table.count == 0;
        if (now_idle != idle) {
            setRecvTimeout(fd, if (now_idle) IDLE_WAKE_MS else BUSY_WAKE_MS);
            idle = now_idle;
        }

        const count = rx.recv(fd) catch |err| switch (err) {
            error.ZixUdp_RecvBatch_RecvFailed,
            error.ZixUdp_RecvBatch_OutOfMemory,
            => blk: {
                log.logSystem(config, .WARN, "recv error: {s}", .{@errorName(err)});

                break :blk 0;
            },
        };

        for (0..count) |index| {
            serve.serveDatagram(
                handler,
                state.table,
                &state.pool,
                &state.replies,
                rx.get(index),
                &tx,
                fd,
                config,
            );
        }
        flushReplies(config, &tx, fd);

        sweepDue(&state, &tx, fd, config, &last_sweep_us);
        flushReplies(config, &tx, fd);
    }

    log.logSystem(
        config,
        .INFO,
        "async worker: {d} requests served",
        .{respond.tl_requests_served},
    );
}

fn runPortable(handler: HandlerFn, config: Config) Error!void {
    const io = config.io;

    const parsed = std.Io.net.IpAddress.parse(config.ip, config.port);
    const bind_addr = parsed catch |err| switch (err) {
        else => {
            log.logSystem(config, .ERROR, "the address is not usable: {s}", .{config.ip});

            return Error.ZixHttp3_Async_ResolveFailed;
        },
    };

    const bound = bind_addr.bind(io, .{
        .mode = .dgram,
        .protocol = .udp,
    }) catch |err| switch (err) {
        else => {
            log.logSystem(
                config,
                .ERROR,
                "bind failed on {s}:{d} ({s})",
                .{
                    config.ip,
                    config.port,
                    @errorName(err),
                },
            );

            return Error.ZixHttp3_Async_BindFailed;
        },
    };
    defer bound.close(io);

    log.logSystem(
        config,
        .INFO,
        "listening on {s}:{d} (fallback)",
        .{
            config.ip,
            config.port,
        },
    );

    const buf = config.allocator.alloc(u8, config.max_recv_buf) catch |err| switch (err) {
        error.OutOfMemory => return Error.ZixHttp3_Async_OutOfMemory,
    };
    defer config.allocator.free(buf);

    var state = try openState(config);
    defer state.close(config);

    var tx = try openSendBatch(config);
    defer tx.deinit();

    // A full batch flushes mid-datagram with NO_SOCKET, the portable sink
    // makes that flush reach the wire.
    tx.portable = .{
        .socket = bound,
        .io = io,
    };

    var last_sweep_us = recovery.nowUs();
    while (true) {
        const message = bound.receive(io, buf) catch |err| switch (err) {
            error.Canceled => break,
            else => {
                log.logSystem(config, .WARN, "receive error: {s}", .{@errorName(err)});

                continue;
            },
        };

        serve.serveDatagram(handler, state.table, &state.pool, &state.replies, .{
            .data = message.data,
            .from = address.ipToSockaddr6(message.from),
        }, &tx, NO_SOCKET, config);
        tx.flushPortable(bound, io);

        sweepDue(&state, &tx, NO_SOCKET, config, &last_sweep_us);
        tx.flushPortable(bound, io);
    }

    log.logSystem(
        config,
        .INFO,
        "async worker: {d} requests served",
        .{respond.tl_requests_served},
    );
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// config.ip is not an IP address
    ZixHttp3_Async_ResolveFailed,
    /// The socket could not bind
    ZixHttp3_Async_BindFailed,
    /// No memory for the table, the pool, or the batches
    ZixHttp3_Async_OutOfMemory,
};

/// Run the single worker on the calling thread until config.io is canceled.
///
/// Note:
/// - Linux batches with recvmmsg and sendmmsg, other targets take one datagram
///   per std.Io receive.
///
/// Param:
/// handler - HandlerFn (the application handler)
/// config - Config (server configuration)
///
/// Return:
/// - void once config.io is canceled
/// - Error.ZixHttp3_Async_ResolveFailed when config.ip is not an IP address
/// - Error.ZixHttp3_Async_BindFailed when the socket cannot bind
/// - Error.ZixHttp3_Async_OutOfMemory when the worker state cannot be allocated
pub fn run(handler: HandlerFn, config: Config) Error!void {
    if (comptime IS_LINUX) return runBatched(handler, config);

    return runPortable(handler, config);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const Context = @import("../Context.zig");
const Logger = @import("../../../logger/Logger.zig");
const Request = @import("../Request.zig");
const Response = @import("../Response.zig");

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

fn testNoop(_: *const Request, _: *Response, _: *Context) anyerror!void {}

test "zix http3 dispatch: async, BUSY_WAKE_MS is the maintenance interval" {
    try std.testing.expectEqual(@as(u32, 5), BUSY_WAKE_MS);
}

test "zix http3 dispatch: async, run with a non-IP address is ResolveFailed" {
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(9063, &logger);
    config.ip = "not-an-ip";

    try std.testing.expectError(Error.ZixHttp3_Async_ResolveFailed, run(testNoop, config));
}

test "zix http3 dispatch: async, run on a non-local address is BindFailed" {
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(9063, &logger);
    config.ip = "203.0.113.1";

    try std.testing.expectError(Error.ZixHttp3_Async_BindFailed, run(testNoop, config));
}

test "zix http3 dispatch: async, openState without memory is OutOfMemory" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{
        .fail_index = 0,
    });
    var config = testConfig(9063, null);
    config.allocator = failing.allocator();

    try std.testing.expectError(Error.ZixHttp3_Async_OutOfMemory, openState(config));
}

test "zix http3 dispatch: async, openSendBatch sizes slots for the send ceiling" {
    const config = testConfig(9063, null);
    var tx = try openSendBatch(config);
    defer tx.deinit();

    try std.testing.expectEqual(serve.sendBufBytes(config), tx.data.len);
}

