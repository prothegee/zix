//! ZIX Tcp dispatch uring model
//!
//! ### file: src/zix/tcp/dispatch/uring.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Linux io_uring model for the framed server: worker threads share nothing,
//! each owns one listener and one UringWorker ring.
//!
//! ### note:
//!
//! Only a FrameFn runs on the ring. A blocking per-connection handler cannot,
//! the server runs it on the epoll model instead. There is no fallback: when
//! a ring cannot be created, run() returns SetupFailed.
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
const Config = @import("../Config.zig");
const FrameFn = @import("../frame.zig").FrameFn;
const UringWorker = @import("UringWorker.zig");
const log = @import("../log.zig");

// --------------------------------------------------------- //
// Private:

/// One worker's setup, passed by value to the spawned thread.
const WorkerCtx = struct {
    config: Config,
    frame_fn: FrameFn,
    listener: std.Io.net.Server,
    allocator: std.mem.Allocator,
    worker_id: usize,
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

fn closeListeners(listeners: []std.Io.net.Server, io: std.Io) void {
    for (listeners) |*listener| listener.deinit(io);
}

fn failSetup(ctx: *const WorkerCtx) void {
    ctx.failed.store(true, .release);
    ctx.stop.store(true, .release);
}

/// Build the ring on this thread and serve until the group stops. The ring
/// must be used by the thread that created it.
fn workerMain(ctx: WorkerCtx) void {
    const io = ctx.config.io;
    var listener = ctx.listener;
    defer listener.deinit(io);

    var worker = UringWorker.init(
        ctx.allocator,
        ctx.config,
        listener.socket.handle,
        ctx.frame_fn,
    ) catch |err| switch (err) {
        else => {
            log.logSystem(
                ctx.config,
                .ERROR,
                "uring worker {d} could not start ({s})",
                .{ ctx.worker_id, @errorName(err) },
            );
            failSetup(&ctx);

            return;
        },
    };
    defer worker.deinit();

    worker.service(ctx.stop) catch |err| switch (err) {
        else => {
            log.logSystem(
                ctx.config,
                .ERROR,
                "uring worker {d} stopped ({s})",
                .{ ctx.worker_id, @errorName(err) },
            );
            failSetup(&ctx);

            return;
        },
    };

    log.logSystem(
        ctx.config,
        .INFO,
        "uring worker {d}: {d} frames served",
        .{ ctx.worker_id, worker.frames_served },
    );
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The target is not Linux
    ZixTcp_Uring_Unsupported,
    /// config.ip is not an IP address
    ZixTcp_Uring_ResolveFailed,
    /// bind or listen of one worker listener failed
    ZixTcp_Uring_ListenFailed,
    /// No memory for the listener or thread tables
    ZixTcp_Uring_OutOfMemory,
    /// A worker thread could not start
    ZixTcp_Uring_SpawnFailed,
    /// A worker could not create or run its ring
    ZixTcp_Uring_SetupFailed,
};

/// Run one framed uring worker per CPU, or per config.workers when non-zero.
///
/// Note:
/// - Each worker binds its own listener on the same port (SO_REUSEPORT), the
///   kernel spreads new connections across them.
///
/// Param:
/// config - Config (server configuration)
/// frame_fn - FrameFn (per-frame callback, runs on the worker ring)
///
/// Return:
/// - void when every worker stops cleanly
/// - Error.ZixTcp_Uring_Unsupported when the target is not Linux
/// - Error.ZixTcp_Uring_ResolveFailed when config.ip is not an IP address
/// - Error.ZixTcp_Uring_ListenFailed when a listener cannot bind
/// - Error.ZixTcp_Uring_OutOfMemory when the tables cannot be allocated
/// - Error.ZixTcp_Uring_SpawnFailed when a worker thread cannot start
/// - Error.ZixTcp_Uring_SetupFailed when a worker ring cannot start or run
pub fn run(config: Config, frame_fn: FrameFn) Error!void {
    if (comptime builtin.target.os.tag != .linux) return Error.ZixTcp_Uring_Unsupported;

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

            return Error.ZixTcp_Uring_ResolveFailed;
        },
    };

    const listeners = allocator.alloc(std.Io.net.Server, workers) catch |err| switch (err) {
        error.OutOfMemory => return Error.ZixTcp_Uring_OutOfMemory,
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

                return Error.ZixTcp_Uring_ListenFailed;
            },
        };
    }

    const threads = allocator.alloc(std.Thread, workers) catch |err| switch (err) {
        error.OutOfMemory => {
            closeListeners(listeners, io);

            return Error.ZixTcp_Uring_OutOfMemory;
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
                .frame_fn = frame_fn,
                .listener = listeners[spawned],
                .allocator = allocator,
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

                return Error.ZixTcp_Uring_SpawnFailed;
            },
        };
    }

    log.logSystem(
        config,
        .INFO,
        "listening on {s}:{d} (io_uring framed, {d} workers)",
        .{ config.ip, config.port, workers },
    );

    for (threads) |thread| thread.join();

    if (failed.load(.acquire)) return Error.ZixTcp_Uring_SetupFailed;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const Logger = @import("../../logger/Logger.zig");
const frame = @import("../frame.zig");

fn testConfig(ip: []const u8, port: u16, logger: ?*Logger) Config {
    return .{
        .io = std.testing.io,
        .ip = ip,
        .port = port,
        .dispatch_model = .URING,
        .uring_max_conns_per_worker = 1024,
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

/// Whether this host can create a ring at all.
fn testRingAvailable() bool {
    var ring = std.os.linux.IoUring.init(8, 0) catch |err| switch (err) {
        else => return false,
    };
    ring.deinit();

    return true;
}

test "zix tcp: uring, workerCount keeps an explicit count" {
    try std.testing.expectEqual(@as(usize, 2), workerCount(2));
}

test "zix tcp: uring, workerCount of 0 falls back to at least one" {
    try std.testing.expect(workerCount(0) >= 1);
}

test "zix tcp: uring, failSetup sets failed and stop" {
    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);

    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var listener = try address.listen(std.testing.io, .{});
    defer listener.deinit(std.testing.io);

    const ctx: WorkerCtx = .{
        .config = testConfig("127.0.0.1", 0, null),
        .frame_fn = testEchoFrame,
        .listener = listener,
        .allocator = std.testing.allocator,
        .worker_id = 0,
        .stop = &stop,
        .failed = &failed,
    };

    failSetup(&ctx);

    try std.testing.expect(stop.load(.acquire));
    try std.testing.expect(failed.load(.acquire));
}

test "zix tcp: uring, run with a non-IP address is ResolveFailed" {
    // Console off: the expected error line must not reach std.log.err.
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    try std.testing.expectError(
        Error.ZixTcp_Uring_ResolveFailed,
        run(testConfig("not-an-ip", 9300, &logger), testEchoFrame),
    );
}

test "zix tcp: uring, run on a non-local address is ListenFailed" {
    // Console off: the expected error line must not reach std.log.err.
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig("192.0.2.1", 9300, &logger);
    config.workers = 2;

    try std.testing.expectError(Error.ZixTcp_Uring_ListenFailed, run(config, testEchoFrame));
}

test "zix tcp: uring, workerMain serves a frame and stops" {
    // A sandbox without io_uring cannot run this test.
    if (!testRingAvailable()) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);

    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    const listener = try address.listen(std.testing.io, .{});
    const listen_address = listener.socket.address;

    const thread = try std.Thread.spawn(.{}, workerMain, .{WorkerCtx{
        .config = testConfig("127.0.0.1", 0, &logger),
        .frame_fn = testEchoFrame,
        .listener = listener,
        .allocator = std.testing.allocator,
        .worker_id = 0,
        .stop = &stop,
        .failed = &failed,
    }});

    const client = try listen_address.connect(std.testing.io, .{
        .mode = .stream,
    });

    var write_buf: [64]u8 = undefined;
    var stream_writer = client.writer(std.testing.io, &write_buf);
    const sent = frame.writeFrame(&stream_writer.interface, "uring");

    var read_buf: [64]u8 = undefined;
    var stream_reader = client.reader(std.testing.io, &read_buf);
    var out: [16]u8 = undefined;
    const reply = frame.readFrame(&stream_reader.interface, &out);

    client.close(std.testing.io);
    stop.store(true, .release);
    thread.join();

    try sent;
    try std.testing.expectEqualStrings("uring", try reply);
    try std.testing.expect(!failed.load(.acquire));
}

