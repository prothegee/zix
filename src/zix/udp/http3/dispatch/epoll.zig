//! ZIX Http3 dispatch epoll model
//!
//! ### file: src/zix/udp/http3/dispatch/epoll.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! .EPOLL model: one SO_REUSEPORT worker per CPU, each with its own socket,
//! epoll fd, connection table, and pool. Linux only.
//!
//! ### note:
//!
//! A worker waits BUSY_WAIT_MS while it holds a connection, so a PTO and the
//! idle sweep run without traffic, and IDLE_WAIT_MS otherwise.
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
const WorkerCtx = @import("WorkerCtx.zig");
const WorkerState = @import("WorkerState.zig");
const cpu_affinity = @import("../../../multiplexers/cpu_affinity.zig");
const gso = @import("../../datagram/gso.zig");
const handler_mod = @import("../handler.zig");
const log = @import("../log.zig");
const maintenance = @import("../serve/maintenance.zig");
const recovery = @import("../quic/recovery.zig");
const respond = @import("../serve/respond.zig");
const reuseport = @import("../../../multiplexers/reuseport.zig");
const serve = @import("../serve/serve.zig");
const socket = @import("../../datagram/socket.zig");

const HandlerFn = handler_mod.HandlerFn;

// --------------------------------------------------------- //
// Private:

const IS_LINUX = builtin.target.os.tag == .linux;

/// epoll_wait timeout with no connection: bounds how long a stop takes.
const IDLE_WAIT_MS: i32 = 1000;

/// epoll_wait timeout with a connection: the maintenance interval.
const BUSY_WAIT_MS: i32 = @intCast(maintenance.MAINTENANCE_INTERVAL_US / std.time.us_per_ms);

/// Datagrams one wake drains at most, so the sweep still runs under load.
const MAX_DRAIN_PER_WAKE: usize = 4096;

const SO_BUSY_POLL: u32 = 46;

fn workerCount(workers: usize) usize {
    if (workers != 0) return workers;

    return cpu_affinity.availableCpuCount();
}

fn setBusyPoll(fd: std.posix.socket_t, us: u32) void {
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

fn closeSockets(fds: []const std.posix.socket_t) void {
    for (fds) |fd| socket.close(fd);
}

fn bindFailed(
    config: Config,
    bound: []const std.posix.socket_t,
    err: socket.Error,
) Error {
    closeSockets(bound);
    log.logSystem(
        config,
        .ERROR,
        "could not bind {s}:{d} ({s})",
        .{
            config.ip,
            config.port,
            @errorName(err),
        },
    );

    return switch (err) {
        error.ZixUdp_Socket_ParseFailed => Error.ZixHttp3_Epoll_ResolveFailed,
        error.ZixUdp_Socket_SocketFailed,
        error.ZixUdp_Socket_ReusePortFailed,
        error.ZixUdp_Socket_BindFailed,
        => Error.ZixHttp3_Epoll_ListenFailed,
    };
}

fn bindGroup(config: Config, fds: []std.posix.socket_t) Error!void {
    for (fds, 0..) |*fd, bound| {
        fd.* = socket.open(config.ip, config.port, true) catch |err| {
            return bindFailed(config, fds[0..bound], err);
        };
        socket.setSocketBuffers(fd.*, config.socket_rcvbuf, config.socket_sndbuf);
    }
}

/// Flush one round of replies. A failed flush drops the batch, loss recovery
/// resends the stream bytes.
fn flushReplies(tx: *SendBatch, fd: std.posix.socket_t) void {
    tx.flush(fd) catch |err| switch (err) {
        error.ZixUdp_SendBatch_SendFailed,
        error.ZixUdp_SendBatch_OutOfMemory,
        => tx.reset(),
    };
}

/// Drain the socket, at most MAX_DRAIN_PER_WAKE datagrams, flushing after each
/// recvmmsg.
fn drain(
    handler: HandlerFn,
    ctx: *const WorkerCtx,
    state: *WorkerState,
    rx: *RecvBatch,
    tx: *SendBatch,
) void {
    var drained: usize = 0;
    while (drained < MAX_DRAIN_PER_WAKE) {
        const count = rx.recvNow(ctx.fd) catch |err| switch (err) {
            // The next wake retries, the worker keeps serving.
            error.ZixUdp_RecvBatch_RecvFailed,
            error.ZixUdp_RecvBatch_OutOfMemory,
            => break,
        };
        if (count == 0) break;

        drained += count;
        for (0..count) |index| {
            serve.serveDatagram(
                handler,
                state.table,
                &state.pool,
                &state.replies,
                rx.get(index),
                tx,
                ctx.fd,
                ctx.config,
            );
        }
        flushReplies(tx, ctx.fd);
    }
}

fn loop(
    handler: HandlerFn,
    ctx: *const WorkerCtx,
    epfd: std.posix.fd_t,
    state: *WorkerState,
    rx: *RecvBatch,
    tx: *SendBatch,
) void {
    var events: [1]linux.epoll_event = undefined;
    var last_sweep_us = recovery.nowUs();

    while (!ctx.stopped()) {
        const timeout_ms = if (state.table.count > 0) BUSY_WAIT_MS else IDLE_WAIT_MS;
        const rc = linux.epoll_wait(epfd, &events, events.len, timeout_ms);
        switch (linux.errno(rc)) {
            .SUCCESS => {},
            .INTR => continue,
            else => {
                ctx.failSetup();

                return;
            },
        }
        if (rc > 0) drain(handler, ctx, state, rx, tx);

        const now_us = recovery.nowUs();
        if (now_us -| last_sweep_us >= maintenance.MAINTENANCE_INTERVAL_US) {
            maintenance.sweepMaintenance(state.table, tx, ctx.fd, ctx.config, now_us);
            flushReplies(tx, ctx.fd);
            last_sweep_us = now_us;
        }
    }
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The target is not Linux
    ZixHttp3_Epoll_DispatchModelUnsupported,
    /// config.ip is not an IP address
    ZixHttp3_Epoll_ResolveFailed,
    /// bind of one worker socket failed
    ZixHttp3_Epoll_ListenFailed,
    /// No memory for the socket or thread tables
    ZixHttp3_Epoll_OutOfMemory,
    /// A worker thread could not start
    ZixHttp3_Epoll_SpawnFailed,
    /// A worker failed to set up or run its loop
    ZixHttp3_Epoll_SetupFailed,
};

/// One epoll worker: serve ctx.fd until the group stops.
///
/// Note:
/// - Closes ctx.fd before it returns.
/// - The uring worker runs this when io_uring is unavailable.
///
/// Param:
/// handler - HandlerFn (the application handler)
/// ctx - WorkerCtx (config, socket, index, group flags)
///
/// Return:
/// - void
pub fn serveWorker(handler: HandlerFn, ctx: WorkerCtx) void {
    const config = ctx.config;
    defer socket.close(ctx.fd);

    cpu_affinity.pinToCpu(ctx.worker_id);
    setBusyPoll(ctx.fd, config.busy_poll_us);

    const epfd_rc = linux.epoll_create1(linux.EPOLL.CLOEXEC);
    if (linux.errno(epfd_rc) != .SUCCESS) {
        log.logSystem(config, .ERROR, "epoll_create1 failed", .{});
        ctx.failSetup();

        return;
    }
    const epfd: std.posix.fd_t = @intCast(epfd_rc);
    defer _ = linux.close(epfd);

    var watch = linux.epoll_event{
        .events = linux.EPOLL.IN,
        .data = .{
            .fd = ctx.fd,
        },
    };
    if (linux.errno(linux.epoll_ctl(epfd, linux.EPOLL.CTL_ADD, ctx.fd, &watch)) != .SUCCESS) {
        log.logSystem(config, .ERROR, "epoll_ctl ADD failed", .{});
        ctx.failSetup();

        return;
    }

    var state = WorkerState.open(config) catch |err| switch (err) {
        error.ZixHttp3_WorkerState_OutOfMemory => {
            ctx.failSetup();

            return;
        },
    };
    defer state.close(config);

    var rx = RecvBatch.init(
        config.allocator,
        config.recv_batch,
        config.max_recv_buf,
    ) catch |err| switch (err) {
        error.ZixUdp_RecvBatch_OutOfMemory,
        error.ZixUdp_RecvBatch_RecvFailed,
        => {
            ctx.failSetup();

            return;
        },
    };
    defer rx.deinit();

    var tx = SendBatch.init(
        config.allocator,
        config.send_batch,
        serve.sendBufBytes(config),
    ) catch |err| switch (err) {
        error.ZixUdp_SendBatch_OutOfMemory,
        error.ZixUdp_SendBatch_SendFailed,
        => {
            ctx.failSetup();

            return;
        },
    };
    defer tx.deinit();

    tx.gso = config.gso_enabled and gso.probe(ctx.fd);

    loop(handler, &ctx, epfd, &state, &rx, &tx);
    log.logSystem(
        config,
        .INFO,
        "epoll worker {d}: {d} requests served",
        .{
            ctx.worker_id,
            respond.tl_requests_served,
        },
    );
}

/// Run one epoll worker per CPU, or per config.workers when non-zero.
///
/// Note:
/// - Every socket binds here, in worker order, before any worker starts.
/// - With config.reuseport_cbpf, a datagram goes to the worker of the CPU
///   that received it. A kernel that refuses it keeps the default hash.
///
/// Param:
/// handler - HandlerFn (the application handler)
/// config - Config (server configuration)
///
/// Return:
/// - void when every worker stops cleanly
/// - Error.ZixHttp3_Epoll_DispatchModelUnsupported when the target is not Linux
/// - Error.ZixHttp3_Epoll_ResolveFailed when config.ip is not an IP address
/// - Error.ZixHttp3_Epoll_ListenFailed when a worker socket cannot bind
/// - Error.ZixHttp3_Epoll_OutOfMemory when the tables cannot be allocated
/// - Error.ZixHttp3_Epoll_SpawnFailed when a worker thread cannot start
/// - Error.ZixHttp3_Epoll_SetupFailed when a worker loop cannot set up or run
pub fn run(handler: HandlerFn, config: Config) Error!void {
    if (comptime !IS_LINUX) return Error.ZixHttp3_Epoll_DispatchModelUnsupported;

    const allocator = config.allocator;
    const workers = workerCount(config.workers);

    const fds = allocator.alloc(std.posix.socket_t, workers) catch |err| switch (err) {
        error.OutOfMemory => return Error.ZixHttp3_Epoll_OutOfMemory,
    };
    defer allocator.free(fds);

    try bindGroup(config, fds);

    if (config.reuseport_cbpf and !reuseport.attachCpuSteering(fds[0], workers)) {
        log.logSystem(
            config,
            .WARN,
            "reuseport_cbpf refused by the kernel, keeping the default hash",
            .{},
        );
    }

    const threads = allocator.alloc(std.Thread, workers) catch |err| switch (err) {
        error.OutOfMemory => {
            closeSockets(fds);

            return Error.ZixHttp3_Epoll_OutOfMemory;
        },
    };
    defer allocator.free(threads);

    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);

    var spawned: usize = 0;
    while (spawned < workers) : (spawned += 1) {
        threads[spawned] = std.Thread.spawn(
            .{
                .stack_size = config.worker_stack_size_bytes,
            },
            serveWorker,
            .{
                handler,
                WorkerCtx{
                    .config = config,
                    .fd = fds[spawned],
                    .worker_id = spawned,
                    .stop = &stop,
                    .failed = &failed,
                },
            },
        ) catch |err| switch (err) {
            else => {
                stop.store(true, .release);
                closeSockets(fds[spawned..]);
                for (threads[0..spawned]) |thread| thread.join();

                log.logSystem(
                    config,
                    .ERROR,
                    "could not start worker {d} of {d} ({s})",
                    .{
                        spawned,
                        workers,
                        @errorName(err),
                    },
                );

                return Error.ZixHttp3_Epoll_SpawnFailed;
            },
        };
    }

    log.logSystem(
        config,
        .INFO,
        "listening on {s}:{d} ({d} workers, SO_REUSEPORT + epoll)",
        .{
            config.ip,
            config.port,
            workers,
        },
    );

    for (threads) |thread| thread.join();

    if (failed.load(.acquire)) return Error.ZixHttp3_Epoll_SetupFailed;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const Context = @import("../Context.zig");
const Logger = @import("../../../logger/Logger.zig");
const Request = @import("../Request.zig");
const Response = @import("../Response.zig");

fn testNoop(_: *const Request, _: *Response, _: *Context) anyerror!void {}

fn testConfig(ip: []const u8, port: u16, logger: ?*Logger) Config {
    return .{
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        .ip = ip,
        .port = port,
        .dispatch_model = .EPOLL,
        .logger = logger,
    };
}

/// Start one worker on an ephemeral port, and stop it.
fn testWorkerStops(config: Config) !bool {
    const fd = try socket.open("127.0.0.1", 0, true);
    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);

    const thread = try std.Thread.spawn(.{}, serveWorker, .{
        testNoop,
        WorkerCtx{
            .config = config,
            .fd = fd,
            .worker_id = 0,
            .stop = &stop,
            .failed = &failed,
        },
    });
    stop.store(true, .release);
    thread.join();

    return failed.load(.acquire);
}

test "zix http3 dispatch: epoll, workerCount keeps an explicit count" {
    try std.testing.expectEqual(@as(usize, 3), workerCount(3));
}

test "zix http3 dispatch: epoll, workerCount of 0 follows the available CPUs" {
    try std.testing.expectEqual(cpu_affinity.availableCpuCount(), workerCount(0));
}

test "zix http3 dispatch: epoll, BUSY_WAIT_MS is the maintenance interval" {
    try std.testing.expectEqual(@as(i32, 5), BUSY_WAIT_MS);
}

test "zix http3 dispatch: epoll, run with a non-IP address is ResolveFailed" {
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    const config = testConfig("not-an-ip", 9063, &logger);

    try std.testing.expectError(Error.ZixHttp3_Epoll_ResolveFailed, run(testNoop, config));
}

test "zix http3 dispatch: epoll, run on a non-local address is ListenFailed" {
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig("203.0.113.1", 9063, &logger);
    config.workers = 2;

    try std.testing.expectError(Error.ZixHttp3_Epoll_ListenFailed, run(testNoop, config));
}

test "zix http3 dispatch: epoll, serveWorker returns once stop is set" {
    try std.testing.expect(!try testWorkerStops(testConfig("127.0.0.1", 0, null)));
}

test "zix http3 dispatch: epoll, serveWorker without memory fails setup" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{
        .fail_index = 0,
    });
    var config = testConfig("127.0.0.1", 0, null);
    config.allocator = failing.allocator();

    try std.testing.expect(try testWorkerStops(config));
}

