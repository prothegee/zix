//! ZIX fix dispatch epoll
//!
//! ### file: src/zix/tcp/fix/dispatch/epoll.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The .EPOLL dispatch model of the FIX server (Linux): shared-nothing
//! workers, each with its own SO_REUSEPORT listener and epoll instance.
//!
//! ### note:
//!
//! Every listener is bound by run() in worker order before any worker starts,
//! so a failed bind is one honest error and reuseport_cbpf steers group index
//! i to the worker pinned to CPU slot i.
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
const ConnArgs = @import("../ConnArgs.zig");
const ServeOpts = @import("../ServeOpts.zig");
const connection = @import("../connection.zig");
const log = @import("../log.zig");
const AcceptPause = @import("../../../multiplexers/AcceptPause.zig");
const cpu_affinity = @import("../../../multiplexers/cpu_affinity.zig");
const reuseport = @import("../../../multiplexers/reuseport.zig");

// --------------------------------------------------------- //
// Private:

/// Max epoll events drained per epoll_wait call.
const EPOLL_MAX_EVENTS: usize = 512;

/// epoll_wait bound, so a worker sees the stop flag at least this often.
const EPOLL_WAIT_TIMEOUT_MS: i32 = 1000;

/// One worker's setup, passed by value to the spawned thread.
const WorkerCtx = struct {
    config: Config,
    opts: ServeOpts,
    listener: std.Io.net.Server,
    worker_id: usize,
    stop: *std.atomic.Value(bool),
    failed: *std.atomic.Value(bool),
};

fn workerCount(workers: usize) usize {
    if (workers != 0) return workers;

    return cpu_affinity.availableCpuCount();
}

fn setNonBlock(fd: std.posix.fd_t) bool {
    const rc = linux.fcntl(fd, linux.F.GETFL, 0);
    if (linux.errno(rc) != .SUCCESS) return false;

    const flags: linux.O = @bitCast(@as(u32, @intCast(rc)));
    var nonblock = flags;
    nonblock.NONBLOCK = true;
    const bits: u32 = @bitCast(nonblock);
    const set_rc = linux.fcntl(fd, linux.F.SETFL, @intCast(bits));

    return linux.errno(set_rc) == .SUCCESS;
}

fn closeListeners(listeners: []std.Io.net.Server, io: std.Io) void {
    for (listeners) |*listener| listener.deinit(io);
}

fn failSetup(ctx: *const WorkerCtx) void {
    ctx.failed.store(true, .release);
    ctx.stop.store(true, .release);
}

/// Accept every queued connection on listener_fd, start one session task each, and
/// add the count to accepted.
///
/// Return:
/// - null when no connection is left to accept
/// - linux.E when the process is out of descriptors or memory. The listener stays
///   ready, so the caller pauses it.
fn acceptAll(
    ctx: *const WorkerCtx,
    listener_fd: std.posix.fd_t,
    tasks: *std.Io.Group,
    accepted: *u64,
) ?linux.E {
    const io = ctx.config.io;

    while (true) {
        const rc = linux.accept4(listener_fd, null, null, std.posix.SOCK.CLOEXEC);
        switch (linux.errno(rc)) {
            .SUCCESS => {},
            .AGAIN => return null,
            .INTR, .CONNABORTED => continue,
            else => |errno| return if (AcceptPause.outOfResources(errno)) errno else null,
        }

        const fd: std.posix.fd_t = @intCast(rc);
        accepted.* += 1;

        const args = .{ConnArgs{
            .io = io,
            .stream = .{
                .socket = .{
                    .handle = fd,
                    .address = .{ .ip4 = .unspecified(0) },
                },
            },
            .comp_id = ctx.config.comp_id,
            .opts = ctx.opts,
        }};

        tasks.concurrent(io, connection.dispatchConn, args) catch |err| switch (err) {
            error.ConcurrencyUnavailable => @call(.auto, connection.dispatchConn, args),
        };
    }
}

/// Leave the listener alone for a moment after an accept found no free descriptor or
/// memory, and log it.
fn pauseAccept(
    config: Config,
    pause: *AcceptPause,
    epfd: std.posix.fd_t,
    listener_fd: std.posix.fd_t,
    errno: linux.E,
) void {
    @branchHint(.cold);

    const data: u64 = @intCast(listener_fd);
    if (!pause.beginEpoll(epfd, listener_fd, data, AcceptPause.nowMs())) return;

    log.logSystem(config, .WARN, "accept error: {s}", .{@tagName(errno)});
}

fn workerMain(ctx: WorkerCtx) void {
    var worker = ctx;
    const io = worker.config.io;
    defer worker.listener.deinit(io);

    cpu_affinity.pinToCpu(worker.worker_id);

    const listener_fd = worker.listener.socket.handle;
    if (!setNonBlock(listener_fd)) {
        failSetup(&worker);

        return;
    }

    const epfd_rc = linux.epoll_create1(linux.EPOLL.CLOEXEC);
    if (linux.errno(epfd_rc) != .SUCCESS) {
        failSetup(&worker);

        return;
    }
    const epfd: std.posix.fd_t = @intCast(epfd_rc);
    defer _ = linux.close(epfd);

    const listener_data: u64 = @intCast(listener_fd);
    var listener_event = linux.epoll_event{
        .events = linux.EPOLL.IN,
        .data = .{ .u64 = listener_data },
    };
    const add_rc = linux.epoll_ctl(epfd, linux.EPOLL.CTL_ADD, listener_fd, &listener_event);
    if (linux.errno(add_rc) != .SUCCESS) {
        failSetup(&worker);

        return;
    }

    // A group task frees its resources when it returns. cancel() ends the
    // sessions still open when this worker returns.
    var tasks: std.Io.Group = .init;
    defer tasks.cancel(io);

    var accepted: u64 = 0;
    var accept_pause: AcceptPause = .{};
    var events: [EPOLL_MAX_EVENTS]linux.epoll_event = undefined;
    while (!worker.stop.load(.acquire)) {
        const wait_ms = accept_pause.epollWaitMs(
            epfd,
            listener_fd,
            listener_data,
            EPOLL_WAIT_TIMEOUT_MS,
        );
        const wait_rc = linux.epoll_wait(epfd, &events, EPOLL_MAX_EVENTS, wait_ms);
        switch (linux.errno(wait_rc)) {
            .SUCCESS => {},
            .INTR => continue,
            else => {
                failSetup(&worker);

                return;
            },
        }

        const event_count: usize = @intCast(wait_rc);
        for (events[0..event_count]) |event| {
            if (event.data.u64 != listener_data) continue;

            if (acceptAll(&worker, listener_fd, &tasks, &accepted)) |errno| {
                pauseAccept(worker.config, &accept_pause, epfd, listener_fd, errno);
            }
        }
    }

    log.logSystem(
        worker.config,
        .INFO,
        "epoll worker {d}: {d} conns accepted",
        .{ worker.worker_id, accepted },
    );
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The target is not Linux
    ZixFix_Epoll_Unsupported,
    /// config.ip is not an IP address
    ZixFix_Epoll_ResolveFailed,
    /// bind or listen of one worker listener failed
    ZixFix_Epoll_ListenFailed,
    /// No memory for the listener or thread tables
    ZixFix_Epoll_OutOfMemory,
    /// A worker thread could not start
    ZixFix_Epoll_SpawnFailed,
    /// A worker failed to set up its epoll loop
    ZixFix_Epoll_SetupFailed,
};

/// Run one epoll worker per available CPU, or per config.workers when non-zero.
///
/// Note:
/// - Each worker binds its own listener on the same port (SO_REUSEPORT), the
///   kernel spreads new connections across them. Each worker is pinned to its
///   CPU slot.
/// - config.reuseport_cbpf steers a connection to the worker of the CPU that
///   received it. A kernel that refuses it keeps the default hash.
///
/// Param:
/// config - Config (server configuration)
/// opts - ServeOpts (serving knobs of every session)
///
/// Return:
/// - void when every worker stops cleanly
/// - Error.ZixFix_Epoll_Unsupported when the target is not Linux
/// - Error.ZixFix_Epoll_ResolveFailed when config.ip is not an IP address
/// - Error.ZixFix_Epoll_ListenFailed when a listener cannot bind
/// - Error.ZixFix_Epoll_OutOfMemory when the tables cannot be allocated
/// - Error.ZixFix_Epoll_SpawnFailed when a worker thread cannot start
/// - Error.ZixFix_Epoll_SetupFailed when a worker loop cannot set up
pub fn run(config: Config, opts: ServeOpts) Error!void {
    if (comptime builtin.target.os.tag != .linux) return Error.ZixFix_Epoll_Unsupported;

    const io = config.io;
    const allocator = std.heap.smp_allocator;
    const workers = workerCount(config.workers);

    const address = std.Io.net.IpAddress.resolve(
        io,
        config.ip,
        config.port,
    ) catch |err| switch (err) {
        else => {
            log.logSystem(
                config,
                .ERROR,
                "the address is not usable: {s} ({s})",
                .{ config.ip, @errorName(err) },
            );

            return Error.ZixFix_Epoll_ResolveFailed;
        },
    };

    const listeners = allocator.alloc(std.Io.net.Server, workers) catch |err| switch (err) {
        error.OutOfMemory => return Error.ZixFix_Epoll_OutOfMemory,
    };
    defer allocator.free(listeners);

    var bound: usize = 0;
    while (bound < workers) : (bound += 1) {
        listeners[bound] = address.listen(io, .{
            .mode = .stream,
            .protocol = .tcp,
            .reuse_address = true,
            .kernel_backlog = config.kernel_backlog,
        }) catch |err| switch (err) {
            else => {
                closeListeners(listeners[0..bound], io);
                log.logSystem(
                    config,
                    .ERROR,
                    "could not listen on {s}:{d} ({s})",
                    .{ config.ip, config.port, @errorName(err) },
                );

                return Error.ZixFix_Epoll_ListenFailed;
            },
        };
    }

    if (config.reuseport_cbpf and
        !reuseport.attachCpuSteering(listeners[0].socket.handle, workers))
    {
        log.logSystem(
            config,
            .WARN,
            "reuseport_cbpf refused by the kernel, keeping the default hash",
            .{},
        );
    }

    const threads = allocator.alloc(std.Thread, workers) catch |err| switch (err) {
        error.OutOfMemory => {
            closeListeners(listeners, io);

            return Error.ZixFix_Epoll_OutOfMemory;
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
            workerMain,
            .{WorkerCtx{
                .config = config,
                .opts = opts,
                .listener = listeners[spawned],
                .worker_id = spawned,
                .stop = &stop,
                .failed = &failed,
            }},
        ) catch |err| switch (err) {
            else => {
                stop.store(true, .release);
                closeListeners(listeners[spawned..], io);
                for (threads[0..spawned]) |thread| thread.join();

                log.logSystem(
                    config,
                    .ERROR,
                    "could not start worker {d} of {d} ({s})",
                    .{ spawned, workers, @errorName(err) },
                );

                return Error.ZixFix_Epoll_SpawnFailed;
            },
        };
    }

    log.logSystem(
        config,
        .INFO,
        "listening on {s}:{d} (epoll, {d} workers)",
        .{ config.ip, config.port, workers },
    );

    for (threads) |thread| thread.join();

    if (failed.load(.acquire)) return Error.ZixFix_Epoll_SetupFailed;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

/// The epoll code only compiles for Linux.
const linux_only = builtin.target.os.tag == .linux;

const Logger = @import("../../../logger/Logger.zig");
const wire = @import("../wire.zig");
const builder = @import("../builder.zig");
const msg_type = @import("../msg_type.zig");

fn testConfig(ip: []const u8, port: u16, logger: ?*Logger) Config {
    return .{
        .io = std.testing.io,
        .ip = ip,
        .port = port,
        .comp_id = "ZIX",
        .dispatch_model = .EPOLL,
        .workers = 2,
        .logger = logger,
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

/// Send Logon and Logout over a new connection, return every reply byte.
fn testSession(port: u16, out: []u8) ![]const u8 {
    const client = try testConnect(port);
    defer client.close(std.testing.io);

    var msg: [wire.MAX_MSG_SIZE]u8 = undefined;
    var len = try builder.buildMessage(&msg, "CLIENT", "ZIX", 1, msg_type.Logon, &.{});
    len += try builder.buildMessage(msg[len..], "CLIENT", "ZIX", 2, msg_type.Logout, &.{});

    var write_buf: [64]u8 = undefined;
    var stream_writer = client.writer(std.testing.io, &write_buf);
    try stream_writer.interface.writeAll(msg[0..len]);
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

/// One workerMain running on a thread, with its flags and listener port.
const TestWorker = struct {
    thread: std.Thread,
    port: u16,
    stop: *std.atomic.Value(bool),
};

/// Start workerMain on a fresh loopback listener.
fn testStartWorker(
    stop: *std.atomic.Value(bool),
    failed: *std.atomic.Value(bool),
) !TestWorker {
    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    const listener = try address.listen(std.testing.io, .{});
    const port = listener.socket.address.getPort();

    const thread = try std.Thread.spawn(.{}, workerMain, .{WorkerCtx{
        .config = testConfig("127.0.0.1", port, null),
        .opts = .{},
        .listener = listener,
        .worker_id = 0,
        .stop = stop,
        .failed = failed,
    }});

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

fn testListener() !std.Io.net.Server {
    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    const listener = try address.listen(std.testing.io, .{ .mode = .stream });
    try std.testing.expect(setNonBlock(listener.socket.handle));

    return listener;
}

/// Run accept_fn while this process may open no new descriptor.
fn withoutDescriptors(context: anytype, comptime accept_fn: anytype) !?linux.E {
    const saved = try std.posix.getrlimit(.NOFILE);
    var none = saved;
    none.cur = 0;
    try std.posix.setrlimit(.NOFILE, none);

    const failure = accept_fn(context);
    try std.posix.setrlimit(.NOFILE, saved);

    return failure;
}

fn testAccept(listener_fd: std.posix.fd_t) ?linux.E {
    const ctx = WorkerCtx{
        .config = testConfig("127.0.0.1", 0, null),
        .opts = .{},
        .listener = undefined,
        .worker_id = 0,
        .stop = undefined,
        .failed = undefined,
    };
    var tasks: std.Io.Group = .init;
    defer tasks.cancel(std.testing.io);

    var accepted: u64 = 0;

    return acceptAll(&ctx, listener_fd, &tasks, &accepted);
}

test "zix fix: epoll, workerCount uses the configured count" {
    if (comptime !linux_only) return error.SkipZigTest;

    try std.testing.expectEqual(@as(usize, 3), workerCount(3));
}

test "zix fix: epoll, workerCount of 0 is at least one" {
    if (comptime !linux_only) return error.SkipZigTest;

    try std.testing.expect(workerCount(0) >= 1);
}

test "zix fix: epoll, setNonBlock on a bad fd fails" {
    if (comptime !linux_only) return error.SkipZigTest;

    try std.testing.expect(!setNonBlock(-1));
}

test "zix fix: epoll, a non-IP address is ResolveFailed" {
    if (comptime !linux_only) return error.SkipZigTest;

    // Console off: the expected error line must not reach std.log.err.
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    try std.testing.expectError(
        Error.ZixFix_Epoll_ResolveFailed,
        run(testConfig("not-an-ip", 9048, &logger), .{}),
    );
}

test "zix fix: epoll, a non-local address is ListenFailed" {
    if (comptime !linux_only) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    try std.testing.expectError(
        Error.ZixFix_Epoll_ListenFailed,
        run(testConfig("192.0.2.1", 9048, &logger), .{}),
    );
}

test "zix fix: epoll, failSetup sets failed and stop" {
    if (comptime !linux_only) return error.SkipZigTest;

    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);
    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var listener = try address.listen(std.testing.io, .{});
    defer listener.deinit(std.testing.io);

    const ctx: WorkerCtx = .{
        .config = testConfig("127.0.0.1", 9048, null),
        .opts = .{},
        .listener = listener,
        .worker_id = 0,
        .stop = &stop,
        .failed = &failed,
    };
    failSetup(&ctx);

    try std.testing.expect(failed.load(.acquire));
    try std.testing.expect(stop.load(.acquire));
}

test "zix fix: epoll, workerMain serves one session" {
    if (comptime !linux_only) return error.SkipZigTest;

    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);
    const worker = try testStartWorker(&stop, &failed);
    defer testStopWorker(worker);

    var buf: [wire.MAX_MSG_SIZE]u8 = undefined;
    const got = try testSession(worker.port, &buf);

    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, got, "8=FIX.4.2"));
    try std.testing.expect(std.mem.indexOf(u8, got, "35=A\x01") != null);
    try std.testing.expect(std.mem.indexOf(u8, got, "35=5\x01") != null);
    try std.testing.expect(!failed.load(.acquire));
}

test "zix fix: epoll, workerMain serves sessions one after another" {
    if (comptime !linux_only) return error.SkipZigTest;

    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);
    const worker = try testStartWorker(&stop, &failed);
    defer testStopWorker(worker);

    var buf: [wire.MAX_MSG_SIZE]u8 = undefined;
    _ = try testSession(worker.port, &buf);
    const second = try testSession(worker.port, &buf);

    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, second, "8=FIX.4.2"));
}

test "zix fix: epoll, workerMain returns once stop is set" {
    if (comptime !linux_only) return error.SkipZigTest;

    var stop = std.atomic.Value(bool).init(true);
    var failed = std.atomic.Value(bool).init(false);
    const worker = try testStartWorker(&stop, &failed);

    worker.thread.join();

    try std.testing.expect(!failed.load(.acquire));
}

test "zix fix: epoll, acceptAll with nothing pending reports no failure" {
    if (comptime builtin.target.os.tag != .linux) return error.SkipZigTest;

    var listener = try testListener();
    defer listener.deinit(std.testing.io);

    try std.testing.expectEqual(@as(?linux.E, null), testAccept(listener.socket.handle));
}

test "zix fix: epoll, acceptAll reports MFILE when out of descriptors" {
    if (comptime builtin.target.os.tag != .linux) return error.SkipZigTest;

    var listener = try testListener();
    defer listener.deinit(std.testing.io);

    var client = try listener.socket.address.connect(std.testing.io, .{ .mode = .stream });
    defer client.close(std.testing.io);

    const failure = try withoutDescriptors(listener.socket.handle, testAccept);

    try std.testing.expectEqual(@as(?linux.E, .MFILE), failure);
}

