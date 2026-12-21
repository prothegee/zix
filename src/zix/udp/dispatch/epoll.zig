//! ZIX Udp dispatch epoll model
//!
//! ### file: src/zix/udp/dispatch/epoll.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Raw .EPOLL model: one SO_REUSEPORT worker per CPU, each waiting in
//! epoll_wait and draining its socket on every wake.
//!
//! ### note:
//!
//! Shared-nothing: each worker owns its socket, epoll fd, and batches, so the
//! hot path takes no lock. Every socket binds in run(), in worker order,
//! before any worker starts, so a bind failure returns from run() and index i
//! of the REUSEPORT group is worker i.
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
const HandlerFn = @import("../handler.zig").HandlerFn;
const RecvBatch = @import("../datagram/RecvBatch.zig");
const SendBatch = @import("../datagram/SendBatch.zig");
const WorkerCtx = @import("WorkerCtx.zig");
const cpu_affinity = @import("../../multiplexers/cpu_affinity.zig");
const gso = @import("../datagram/gso.zig");
const log = @import("../log.zig");
const reuseport = @import("../../multiplexers/reuseport.zig");
const serve = @import("../serve.zig");
const socket = @import("../datagram/socket.zig");

// --------------------------------------------------------- //
// Private:

const IS_LINUX = builtin.target.os.tag == .linux;

/// epoll_wait bound, so a worker sees the stop flag at least this often.
const EPOLL_WAIT_TIMEOUT_MS: i32 = 1000;

/// Max datagrams drained per wake, so a flood still returns to epoll_wait.
const MAX_DRAIN_PER_WAKE: usize = 4096;

/// SO_BUSY_POLL, not named by std.os.linux.
const SO_BUSY_POLL: u32 = 46;

/// Worker count: config.workers, or one per available CPU when 0.
fn workerCount(workers: usize) usize {
    if (workers != 0) return workers;

    return cpu_affinity.availableCpuCount();
}

/// Spin up to us microseconds before the socket sleeps. 0 leaves it unset.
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

/// Map a socket error onto the same condition of this module.
fn socketError(err: socket.Error) Error {
    return switch (err) {
        error.ZixUdp_Socket_ParseFailed => Error.ZixUdp_Epoll_ParseFailed,
        error.ZixUdp_Socket_SocketFailed => Error.ZixUdp_Epoll_SocketFailed,
        error.ZixUdp_Socket_ReusePortFailed => Error.ZixUdp_Epoll_ReusePortFailed,
        error.ZixUdp_Socket_BindFailed => Error.ZixUdp_Epoll_BindFailed,
    };
}

/// Close the sockets bound so far, log the failed bind, map its error.
fn bindFailed(
    config: Config,
    bound: []const std.posix.socket_t,
    err: socket.Error,
) Error {
    closeSockets(bound);
    log.logSystem(
        config,
        .ERROR,
        "raw could not bind {s}:{d} ({s})",
        .{ config.ip, config.port, @errorName(err) },
    );

    return socketError(err);
}

/// Bind one SO_REUSEPORT socket per entry of fds, in worker order.
fn bindGroup(config: Config, fds: []std.posix.socket_t) Error!void {
    for (fds, 0..) |*fd, bound| {
        fd.* = socket.open(config.ip, config.port, true) catch |err| {
            return bindFailed(config, fds[0..bound], err);
        };
    }
}

/// Receive and serve until the queue is empty or the drain cap is hit.
fn drain(
    comptime handler: HandlerFn,
    fd: std.posix.socket_t,
    rx: *RecvBatch,
    tx: *SendBatch,
) usize {
    var drained: usize = 0;
    while (drained < MAX_DRAIN_PER_WAKE) {
        const count = rx.recvNow(fd) catch |err| switch (err) {
            // The next wake retries, the worker keeps serving.
            error.ZixUdp_RecvBatch_RecvFailed,
            error.ZixUdp_RecvBatch_OutOfMemory,
            => break,
        };
        if (count == 0) break;

        drained += count;
        for (0..count) |index| serve.serveDatagram(handler, rx.get(index), tx, fd);

        tx.flush(fd) catch |err| switch (err) {
            // UDP gives no delivery guarantee: drop the batch, keep serving.
            error.ZixUdp_SendBatch_SendFailed,
            error.ZixUdp_SendBatch_OutOfMemory,
            => tx.reset(),
        };
    }

    return drained;
}

/// Worker body after its loop is set up.
fn loop(
    comptime handler: HandlerFn,
    ctx: *const WorkerCtx,
    epfd: std.posix.fd_t,
    rx: *RecvBatch,
    tx: *SendBatch,
) u64 {
    var served: u64 = 0;
    var events: [1]linux.epoll_event = undefined;

    while (!ctx.stopped()) {
        const rc = linux.epoll_wait(epfd, &events, events.len, EPOLL_WAIT_TIMEOUT_MS);
        switch (linux.errno(rc)) {
            .SUCCESS => {},
            .INTR => continue,
            else => {
                ctx.failSetup();

                return served;
            },
        }
        if (rc == 0) continue;

        served += drain(handler, ctx.fd, rx, tx);
    }

    return served;
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The target is not Linux
    ZixUdp_Epoll_DispatchModelUnsupported,
    /// E.Q.: error.ZixUdp_Socket_ParseFailed
    ZixUdp_Epoll_ParseFailed,
    /// E.Q.: error.ZixUdp_Socket_SocketFailed
    ZixUdp_Epoll_SocketFailed,
    /// E.Q.: error.ZixUdp_Socket_ReusePortFailed
    ZixUdp_Epoll_ReusePortFailed,
    /// E.Q.: error.ZixUdp_Socket_BindFailed
    ZixUdp_Epoll_BindFailed,
    /// No memory for the socket or thread tables
    ZixUdp_Epoll_OutOfMemory,
    /// A worker thread could not start
    ZixUdp_Epoll_SpawnFailed,
    /// A worker failed to set up or run its epoll loop
    ZixUdp_Epoll_SetupFailed,
};

/// One epoll worker: watch ctx.fd and serve until the group stops.
///
/// Note:
/// - Also the .URING worker fallback when io_uring is unavailable.
/// - Closes ctx.fd before it returns.
///
/// Param:
/// handler - comptime HandlerFn (the raw handler)
/// ctx - WorkerCtx (socket, index, and group flags)
///
/// Return:
/// - void (a setup failure sets ctx.failed)
pub fn serveWorker(comptime handler: HandlerFn, ctx: WorkerCtx) void {
    const config = ctx.config;
    defer socket.close(ctx.fd);

    cpu_affinity.pinToCpu(ctx.worker_id);
    setBusyPoll(ctx.fd, config.busy_poll_us);

    const epfd_rc = linux.epoll_create1(linux.EPOLL.CLOEXEC);
    if (linux.errno(epfd_rc) != .SUCCESS) {
        log.logSystem(config, .ERROR, "raw epoll_create1 failed", .{});
        ctx.failSetup();

        return;
    }
    const epfd: std.posix.fd_t = @intCast(epfd_rc);
    defer _ = linux.close(epfd);

    var watch = linux.epoll_event{
        .events = linux.EPOLL.IN,
        .data = .{ .fd = ctx.fd },
    };
    if (linux.errno(linux.epoll_ctl(epfd, linux.EPOLL.CTL_ADD, ctx.fd, &watch)) != .SUCCESS) {
        log.logSystem(config, .ERROR, "raw epoll_ctl ADD failed", .{});
        ctx.failSetup();

        return;
    }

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

    const buf_bytes = config.send_batch * config.max_recv_buf;
    var tx = SendBatch.init(
        config.allocator,
        config.send_batch,
        buf_bytes,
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

    const served = loop(handler, &ctx, epfd, &rx, &tx);
    log.logSystem(
        config,
        .INFO,
        "epoll worker {d}: {d} datagrams served",
        .{ ctx.worker_id, served },
    );
}

/// Run one epoll worker per CPU, or per config.workers when non-zero.
///
/// Note:
/// - With config.reuseport_cbpf, a datagram goes to the worker of the CPU
///   that received it. A kernel that refuses it keeps the default hash.
///
/// Param:
/// handler - comptime HandlerFn (the raw handler)
/// config - Config (server configuration)
///
/// Return:
/// - void when every worker stops cleanly
/// - Error.ZixUdp_Epoll_DispatchModelUnsupported when the target is not Linux
/// - Error.ZixUdp_Epoll_ParseFailed when config.ip is not an IP address
/// - Error.ZixUdp_Epoll_SocketFailed when a worker socket cannot be created
/// - Error.ZixUdp_Epoll_ReusePortFailed when SO_REUSEPORT is refused
/// - Error.ZixUdp_Epoll_BindFailed when a worker socket cannot bind
/// - Error.ZixUdp_Epoll_OutOfMemory when the tables cannot be allocated
/// - Error.ZixUdp_Epoll_SpawnFailed when a worker thread cannot start
/// - Error.ZixUdp_Epoll_SetupFailed when a worker loop cannot set up or run
pub fn run(comptime handler: HandlerFn, config: Config) Error!void {
    if (comptime !IS_LINUX) return Error.ZixUdp_Epoll_DispatchModelUnsupported;

    const allocator = config.allocator;
    const workers = workerCount(config.workers);

    const fds = allocator.alloc(std.posix.socket_t, workers) catch |err| switch (err) {
        error.OutOfMemory => return Error.ZixUdp_Epoll_OutOfMemory,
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

            return Error.ZixUdp_Epoll_OutOfMemory;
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
                    .{ spawned, workers, @errorName(err) },
                );

                return Error.ZixUdp_Epoll_SpawnFailed;
            },
        };
    }

    log.logSystem(
        config,
        .INFO,
        "raw listening on {s}:{d} ({d} workers, SO_REUSEPORT + epoll)",
        .{ config.ip, config.port, workers },
    );

    for (threads) |thread| thread.join();

    if (failed.load(.acquire)) return Error.ZixUdp_Epoll_SetupFailed;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const Logger = @import("../../logger/Logger.zig");
const Sink = @import("../Sink.zig");
const address = @import("../datagram/address.zig");
const socket_poll = @import("../../utils/socket/poll.zig");

/// One serveWorker running on a thread, with its flags and port.
const TestWorker = struct {
    thread: std.Thread,
    port: u16,
    stop: *std.atomic.Value(bool),
};

fn testEcho(datagram: []const u8, _: *const std.Io.net.IpAddress, sink: *Sink) void {
    sink.reply(datagram);
}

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

/// Port a raw socket is bound to.
fn testBoundPort(fd: std.posix.socket_t) !u16 {
    var bound: std.posix.sockaddr.in6 = undefined;
    var len: std.posix.socklen_t = address.SOCKADDR_IN6_LEN;
    const rc = linux.getsockname(fd, @ptrCast(&bound), &len);
    if (linux.errno(rc) != .SUCCESS) return error.TestGetsocknameFailed;

    return std.mem.bigToNative(u16, bound.port);
}

/// Start serveWorker on a fresh loopback socket.
fn testStartWorker(
    logger: *Logger,
    stop: *std.atomic.Value(bool),
    failed: *std.atomic.Value(bool),
) !TestWorker {
    const fd = try socket.open("127.0.0.1", 0, true);
    const port = try testBoundPort(fd);

    const thread = try std.Thread.spawn(.{}, serveWorker, .{
        testEcho,
        WorkerCtx{
            .config = testConfig("127.0.0.1", port, logger),
            .fd = fd,
            .worker_id = 0,
            .stop = stop,
            .failed = failed,
        },
    });

    return .{
        .thread = thread,
        .port = port,
        .stop = stop,
    };
}

fn testStopWorker(worker: TestWorker) void {
    worker.stop.store(true, .release);
    worker.thread.join();
}

/// Send bytes to 127.0.0.1:port from a fresh socket, return the reply.
fn testRoundtrip(port: u16, bytes: []const u8, out: []u8) ![]u8 {
    const local = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    const client = try local.bind(std.testing.io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
    defer client.close(std.testing.io);

    const dest = try std.Io.net.IpAddress.parse("127.0.0.1", port);
    try client.send(std.testing.io, &dest, bytes);

    if (!try socket_poll.waitReady(client.handle, socket_poll.READABLE, 3000)) {
        return error.TestNoReply;
    }

    const message = try client.receive(std.testing.io, out);

    return message.data;
}

test "zix udp: epoll, socketError keeps the condition name" {
    try std.testing.expectEqual(
        Error.ZixUdp_Epoll_ParseFailed,
        socketError(error.ZixUdp_Socket_ParseFailed),
    );
    try std.testing.expectEqual(
        Error.ZixUdp_Epoll_SocketFailed,
        socketError(error.ZixUdp_Socket_SocketFailed),
    );
    try std.testing.expectEqual(
        Error.ZixUdp_Epoll_ReusePortFailed,
        socketError(error.ZixUdp_Socket_ReusePortFailed),
    );
    try std.testing.expectEqual(
        Error.ZixUdp_Epoll_BindFailed,
        socketError(error.ZixUdp_Socket_BindFailed),
    );
}

test "zix udp: epoll, workerCount keeps an explicit count" {
    try std.testing.expectEqual(@as(usize, 3), workerCount(3));
}

test "zix udp: epoll, workerCount of 0 is at least one" {
    try std.testing.expect(workerCount(0) >= 1);
}

test "zix udp: epoll, workerCount of 0 follows the available CPUs" {
    try std.testing.expectEqual(cpu_affinity.availableCpuCount(), workerCount(0));
}

test "zix udp: epoll, run with a non-IP address is ParseFailed" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    // Console off: the expected error line must not reach std.log.err.
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    try std.testing.expectError(
        Error.ZixUdp_Epoll_ParseFailed,
        run(testEcho, testConfig("not-an-ip", 9100, &logger)),
    );
}

test "zix udp: epoll, run on a non-local address is BindFailed" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig("192.0.2.1", 9100, &logger);
    config.workers = 2;

    try std.testing.expectError(Error.ZixUdp_Epoll_BindFailed, run(testEcho, config));
}

test "zix udp: epoll, run without memory for the tables is OutOfMemory" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig("127.0.0.1", 9100, &logger);
    config.allocator = std.testing.failing_allocator;

    try std.testing.expectError(Error.ZixUdp_Epoll_OutOfMemory, run(testEcho, config));
}

test "zix udp: epoll, serveWorker echoes a datagram" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);
    const worker = try testStartWorker(&logger, &stop, &failed);

    var out: [64]u8 = undefined;
    const reply = testRoundtrip(worker.port, "ping", &out);

    testStopWorker(worker);

    try std.testing.expectEqualStrings("ping", try reply);
    try std.testing.expect(!failed.load(.acquire));
}

test "zix udp: epoll, serveWorker serves datagrams one after another" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);
    const worker = try testStartWorker(&logger, &stop, &failed);

    var first_out: [64]u8 = undefined;
    var second_out: [64]u8 = undefined;
    const first = testRoundtrip(worker.port, "one", &first_out);
    const second = testRoundtrip(worker.port, "two", &second_out);

    testStopWorker(worker);

    try std.testing.expectEqualStrings("one", try first);
    try std.testing.expectEqualStrings("two", try second);
}

test "zix udp: epoll, serveWorker returns once stop is set" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var stop = std.atomic.Value(bool).init(true);
    var failed = std.atomic.Value(bool).init(false);
    const worker = try testStartWorker(&logger, &stop, &failed);

    worker.thread.join();

    try std.testing.expect(!failed.load(.acquire));
}

test "zix udp: epoll, serveWorker without memory for a batch fails setup" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);

    var config = testConfig("127.0.0.1", 0, &logger);
    config.allocator = std.testing.failing_allocator;

    serveWorker(testEcho, .{
        .config = config,
        .fd = try socket.open("127.0.0.1", 0, true),
        .worker_id = 0,
        .stop = &stop,
        .failed = &failed,
    });

    try std.testing.expect(failed.load(.acquire));
    try std.testing.expect(stop.load(.acquire));
}

