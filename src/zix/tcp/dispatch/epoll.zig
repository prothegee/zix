//! ZIX Tcp dispatch epoll model
//!
//! ### file: src/zix/tcp/dispatch/epoll.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Linux epoll model: worker threads share nothing, each owns one listener
//! and one epoll instance, and hands each accepted connection to an io task.
//!
//! ### note:
//!
//! A worker only accepts. The handler (or the blocking frame loop) runs as an
//! io task, so a long connection never blocks the accept loop. All listeners
//! bind before any worker starts, so a bind failure returns from run().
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
const HandlerFn = @import("../handler.zig").HandlerFn;
const FrameFn = @import("../frame.zig").FrameFn;
const connection = @import("../connection.zig");
const log = @import("../log.zig");
const AcceptPause = @import("../../multiplexers/AcceptPause.zig");

// --------------------------------------------------------- //
// Private:

/// Max epoll events drained per epoll_wait call.
const EPOLL_MAX_EVENTS: usize = 512;

/// epoll_wait bound, so a worker sees the stop flag at least this often.
const EPOLL_WAIT_TIMEOUT_MS: i32 = 1000;

/// One worker's setup, passed by value to the spawned thread.
const WorkerCtx = struct {
    config: Config,
    handler: ?HandlerFn,
    frame_fn: ?FrameFn,
    listener: std.Io.net.Server,
    stop: *std.atomic.Value(bool),
    failed: *std.atomic.Value(bool),
};

fn workerCount(workers: usize) usize {
    if (workers != 0) return workers;

    const cpu = std.Thread.getCpuCount() catch |err| switch (err) {
        else => 1,
    };

    return @max(1, cpu);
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

/// Accept every queued connection on listener_fd and start one io task each.
///
/// Return:
/// - null when no connection is left to accept
/// - linux.E when the process is out of descriptors or memory. The listener stays
///   ready, so the caller pauses it.
fn acceptAll(
    ctx: *const WorkerCtx,
    listener_fd: std.posix.fd_t,
    tasks: *std.Io.Group,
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
        connection.applyConnTimeout(fd, ctx.config.recv_timeout_ms, ctx.config.send_timeout_ms);

        const args = .{ConnArgs{
            .io = io,
            .stream = .{
                .socket = .{
                    .handle = fd,
                    .address = .{ .ip4 = .unspecified(0) },
                },
            },
            .handler = ctx.handler,
            .frame_fn = ctx.frame_fn,
            .logger = ctx.config.logger,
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
    // connections still open when this worker returns.
    var tasks: std.Io.Group = .init;
    defer tasks.cancel(io);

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

            if (acceptAll(&worker, listener_fd, &tasks)) |errno| {
                pauseAccept(worker.config, &accept_pause, epfd, listener_fd, errno);
            }
        }
    }
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The target is not Linux
    ZixTcp_Epoll_Unsupported,
    /// config.ip is not an IP address
    ZixTcp_Epoll_ResolveFailed,
    /// bind or listen of one worker listener failed
    ZixTcp_Epoll_ListenFailed,
    /// No memory for the listener or thread tables
    ZixTcp_Epoll_OutOfMemory,
    /// A worker thread could not start
    ZixTcp_Epoll_SpawnFailed,
    /// A worker failed to set up its epoll loop
    ZixTcp_Epoll_SetupFailed,
};

/// Run one epoll worker per CPU, or per config.workers when non-zero.
///
/// Note:
/// - Each worker binds its own listener on the same port (SO_REUSEPORT), the
///   kernel spreads new connections across them.
///
/// Param:
/// config - Config (server configuration)
/// handler - ?HandlerFn (per-connection handler, owns each stream)
/// frame_fn - ?FrameFn (per-frame callback, wins over handler when set)
///
/// Return:
/// - void when every worker stops cleanly
/// - Error.ZixTcp_Epoll_Unsupported when the target is not Linux
/// - Error.ZixTcp_Epoll_ResolveFailed when config.ip is not an IP address
/// - Error.ZixTcp_Epoll_ListenFailed when a listener cannot bind
/// - Error.ZixTcp_Epoll_OutOfMemory when the tables cannot be allocated
/// - Error.ZixTcp_Epoll_SpawnFailed when a worker thread cannot start
/// - Error.ZixTcp_Epoll_SetupFailed when a worker loop cannot set up
pub fn run(config: Config, handler: ?HandlerFn, frame_fn: ?FrameFn) Error!void {
    if (comptime builtin.target.os.tag != .linux) return Error.ZixTcp_Epoll_Unsupported;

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

            return Error.ZixTcp_Epoll_ResolveFailed;
        },
    };

    const listeners = allocator.alloc(std.Io.net.Server, workers) catch |err| switch (err) {
        error.OutOfMemory => return Error.ZixTcp_Epoll_OutOfMemory,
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

                return Error.ZixTcp_Epoll_ListenFailed;
            },
        };
    }

    const threads = allocator.alloc(std.Thread, workers) catch |err| switch (err) {
        error.OutOfMemory => {
            closeListeners(listeners, io);

            return Error.ZixTcp_Epoll_OutOfMemory;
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
                .handler = handler,
                .frame_fn = frame_fn,
                .listener = listeners[spawned],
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

                return Error.ZixTcp_Epoll_SpawnFailed;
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

    if (failed.load(.acquire)) return Error.ZixTcp_Epoll_SetupFailed;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const Logger = @import("../../logger/Logger.zig");
const frame = @import("../frame.zig");
const echoHandler = @import("../handler.zig").echoHandler;

/// One workerMain running on a thread, with its flags and listener port.
const TestWorker = struct {
    thread: std.Thread,
    port: u16,
    stop: *std.atomic.Value(bool),
    failed: *std.atomic.Value(bool),
};

fn testConfig(ip: []const u8, port: u16, logger: ?*Logger) Config {
    return .{
        .io = std.testing.io,
        .ip = ip,
        .port = port,
        .dispatch_model = .EPOLL,
        .logger = logger,
    };
}

/// Reply to every frame with the same payload.
fn testEchoFrame(payload: []const u8, fd: std.posix.fd_t) void {
    frame.frameRespond(fd, payload) catch |err| switch (err) {
        // The test client reads the reply, a failure shows up there.
        else => {},
    };
}

/// Start workerMain on a fresh loopback listener.
fn testStartWorker(
    handler: ?HandlerFn,
    frame_fn: ?FrameFn,
    stop: *std.atomic.Value(bool),
    failed: *std.atomic.Value(bool),
) !TestWorker {
    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    const listener = try address.listen(std.testing.io, .{});
    const port = listener.socket.address.getPort();

    const thread = try std.Thread.spawn(.{}, workerMain, .{WorkerCtx{
        .config = testConfig("127.0.0.1", port, null),
        .handler = handler,
        .frame_fn = frame_fn,
        .listener = listener,
        .stop = stop,
        .failed = failed,
    }});

    return .{
        .thread = thread,
        .port = port,
        .stop = stop,
        .failed = failed,
    };
}

fn testStopWorker(worker: TestWorker) void {
    worker.stop.store(true, .release);
    worker.thread.join();
}

/// Send one frame to 127.0.0.1:port and read the reply.
fn testRoundtrip(port: u16, payload: []const u8, out: []u8) ![]u8 {
    const address = try std.Io.net.IpAddress.parse("127.0.0.1", port);
    const client = try address.connect(std.testing.io, .{
        .mode = .stream,
    });
    defer client.close(std.testing.io);

    var write_buf: [64]u8 = undefined;
    var stream_writer = client.writer(std.testing.io, &write_buf);
    try frame.writeFrame(&stream_writer.interface, payload);

    var read_buf: [64]u8 = undefined;
    var stream_reader = client.reader(std.testing.io, &read_buf);

    return frame.readFrame(&stream_reader.interface, out);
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
        .handler = null,
        .frame_fn = null,
        .listener = undefined,
        .stop = undefined,
        .failed = undefined,
    };
    var tasks: std.Io.Group = .init;
    defer tasks.cancel(std.testing.io);

    return acceptAll(&ctx, listener_fd, &tasks);
}

test "zix tcp: epoll, workerCount keeps an explicit count" {
    try std.testing.expectEqual(@as(usize, 3), workerCount(3));
}

test "zix tcp: epoll, workerCount of 0 falls back to at least one" {
    try std.testing.expect(workerCount(0) >= 1);
}

test "zix tcp: epoll, setNonBlock on a bad fd fails" {
    try std.testing.expect(!setNonBlock(-1));
}

test "zix tcp: epoll, failSetup sets failed and stop" {
    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);

    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var listener = try address.listen(std.testing.io, .{});
    defer listener.deinit(std.testing.io);

    const ctx: WorkerCtx = .{
        .config = testConfig("127.0.0.1", 0, null),
        .handler = echoHandler,
        .frame_fn = null,
        .listener = listener,
        .stop = &stop,
        .failed = &failed,
    };

    failSetup(&ctx);

    try std.testing.expect(stop.load(.acquire));
    try std.testing.expect(failed.load(.acquire));
}

test "zix tcp: epoll, run with a non-IP address is ResolveFailed" {
    // Console off: the expected error line must not reach std.log.err.
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    try std.testing.expectError(
        Error.ZixTcp_Epoll_ResolveFailed,
        run(testConfig("not-an-ip", 9300, &logger), echoHandler, null),
    );
}

test "zix tcp: epoll, run on a non-local address is ListenFailed" {
    // Console off: the expected error line must not reach std.log.err.
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig("192.0.2.1", 9300, &logger);
    config.workers = 2;

    try std.testing.expectError(Error.ZixTcp_Epoll_ListenFailed, run(config, echoHandler, null));
}

test "zix tcp: epoll, workerMain echoes a frame through the handler" {
    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);

    const worker = try testStartWorker(echoHandler, null, &stop, &failed);

    var out: [16]u8 = undefined;
    const reply = testRoundtrip(worker.port, "ping", &out);

    testStopWorker(worker);

    try std.testing.expectEqualStrings("ping", try reply);
    try std.testing.expect(!failed.load(.acquire));
}

test "zix tcp: epoll, workerMain serves frames through frame_fn" {
    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);

    const worker = try testStartWorker(null, testEchoFrame, &stop, &failed);

    var out: [16]u8 = undefined;
    const reply = testRoundtrip(worker.port, "frame", &out);

    testStopWorker(worker);

    try std.testing.expectEqualStrings("frame", try reply);
    try std.testing.expect(!failed.load(.acquire));
}

test "zix tcp: epoll, workerMain serves connections one after another" {
    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);

    const worker = try testStartWorker(echoHandler, null, &stop, &failed);

    var first_out: [16]u8 = undefined;
    var second_out: [16]u8 = undefined;
    const first = testRoundtrip(worker.port, "one", &first_out);
    const second = testRoundtrip(worker.port, "two", &second_out);

    testStopWorker(worker);

    try std.testing.expectEqualStrings("one", try first);
    try std.testing.expectEqualStrings("two", try second);
}

test "zix tcp: epoll, workerMain returns once stop is set" {
    var stop = std.atomic.Value(bool).init(true);
    var failed = std.atomic.Value(bool).init(false);

    const worker = try testStartWorker(echoHandler, null, &stop, &failed);

    worker.thread.join();

    try std.testing.expect(!failed.load(.acquire));
}

test "zix tcp: epoll, acceptAll with nothing pending reports no failure" {
    if (comptime builtin.target.os.tag != .linux) return error.SkipZigTest;

    var listener = try testListener();
    defer listener.deinit(std.testing.io);

    try std.testing.expectEqual(@as(?linux.E, null), testAccept(listener.socket.handle));
}

test "zix tcp: epoll, acceptAll reports MFILE when out of descriptors" {
    if (comptime builtin.target.os.tag != .linux) return error.SkipZigTest;

    var listener = try testListener();
    defer listener.deinit(std.testing.io);

    var client = try listener.socket.address.connect(std.testing.io, .{ .mode = .stream });
    defer client.close(std.testing.io);

    const failure = try withoutDescriptors(listener.socket.handle, testAccept);

    try std.testing.expectEqual(@as(?linux.E, .MFILE), failure);
}

