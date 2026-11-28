//! ZIX fix dispatch uring
//!
//! ### file: src/zix/tcp/fix/dispatch/uring.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The .URING dispatch model of the FIX server (Linux): one io_uring worker
//! per CPU, each over its own SO_REUSEPORT listener.
//!
//! ### note:
//!
//! Every listener is bound by run() in worker order before any worker starts.
//! There is no fallback to .EPOLL: a worker whose ring cannot start makes
//! run() return SetupFailed.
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
const ServeOpts = @import("../ServeOpts.zig");
const UringWorker = @import("UringWorker.zig");
const log = @import("../log.zig");
const cpu_affinity = @import("../../../multiplexers/cpu_affinity.zig");
const reuseport = @import("../../../multiplexers/reuseport.zig");

// --------------------------------------------------------- //
// Private:

/// One worker's setup, passed by value to the spawned thread.
const WorkerCtx = struct {
    config: Config,
    opts: ServeOpts,
    listener: std.Io.net.Server,
    allocator: std.mem.Allocator,
    worker_id: usize,
    stop: *std.atomic.Value(bool),
    failed: *std.atomic.Value(bool),
};

fn workerCount(workers: usize) usize {
    if (workers != 0) return workers;

    return cpu_affinity.availableCpuCount();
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

    cpu_affinity.pinToCpu(ctx.worker_id);

    var worker = UringWorker.init(
        ctx.allocator,
        ctx.config,
        listener.socket.handle,
        ctx.opts,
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
        "uring worker {d}: {d} messages served",
        .{ ctx.worker_id, worker.messages_served },
    );
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The target is not Linux
    ZixFix_Uring_Unsupported,
    /// config.ip is not an IP address
    ZixFix_Uring_ResolveFailed,
    /// bind or listen of one worker listener failed
    ZixFix_Uring_ListenFailed,
    /// No memory for the listener or thread tables
    ZixFix_Uring_OutOfMemory,
    /// A worker thread could not start
    ZixFix_Uring_SpawnFailed,
    /// A worker could not create or run its ring
    ZixFix_Uring_SetupFailed,
};

/// Run one uring worker per available CPU, or per config.workers when non-zero.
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
/// - Error.ZixFix_Uring_Unsupported when the target is not Linux
/// - Error.ZixFix_Uring_ResolveFailed when config.ip is not an IP address
/// - Error.ZixFix_Uring_ListenFailed when a listener cannot bind
/// - Error.ZixFix_Uring_OutOfMemory when the tables cannot be allocated
/// - Error.ZixFix_Uring_SpawnFailed when a worker thread cannot start
/// - Error.ZixFix_Uring_SetupFailed when a worker ring cannot start or run
pub fn run(config: Config, opts: ServeOpts) Error!void {
    if (comptime builtin.target.os.tag != .linux) return Error.ZixFix_Uring_Unsupported;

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

            return Error.ZixFix_Uring_ResolveFailed;
        },
    };

    const listeners = allocator.alloc(std.Io.net.Server, workers) catch |err| switch (err) {
        error.OutOfMemory => return Error.ZixFix_Uring_OutOfMemory,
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

                return Error.ZixFix_Uring_ListenFailed;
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

            return Error.ZixFix_Uring_OutOfMemory;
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

                return Error.ZixFix_Uring_SpawnFailed;
            },
        };
    }

    log.logSystem(
        config,
        .INFO,
        "listening on {s}:{d} (io_uring, {d} workers)",
        .{ config.ip, config.port, workers },
    );

    for (threads) |thread| thread.join();

    if (failed.load(.acquire)) return Error.ZixFix_Uring_SetupFailed;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

/// The ring code only compiles for Linux.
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
        .dispatch_model = .URING,
        .workers = 1,
        .uring_max_conns_per_worker = 1024,
        .logger = logger,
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

test "zix fix: uring, workerCount uses the configured count" {
    if (comptime !linux_only) return error.SkipZigTest;

    try std.testing.expectEqual(@as(usize, 3), workerCount(3));
}

test "zix fix: uring, workerCount of 0 is at least one" {
    if (comptime !linux_only) return error.SkipZigTest;

    try std.testing.expect(workerCount(0) >= 1);
}

test "zix fix: uring, failSetup sets failed and stop" {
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
        .allocator = std.testing.allocator,
        .worker_id = 0,
        .stop = &stop,
        .failed = &failed,
    };
    failSetup(&ctx);

    try std.testing.expect(failed.load(.acquire));
    try std.testing.expect(stop.load(.acquire));
}

test "zix fix: uring, a non-IP address is ResolveFailed" {
    if (comptime !linux_only) return error.SkipZigTest;

    // Console off: the expected error line must not reach std.log.err.
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    try std.testing.expectError(
        Error.ZixFix_Uring_ResolveFailed,
        run(testConfig("not-an-ip", 9048, &logger), .{}),
    );
}

test "zix fix: uring, a non-local address is ListenFailed" {
    if (comptime !linux_only) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    try std.testing.expectError(
        Error.ZixFix_Uring_ListenFailed,
        run(testConfig("192.0.2.1", 9048, &logger), .{}),
    );
}

test "zix fix: uring, workerMain serves a session and stops" {
    if (comptime !linux_only) return error.SkipZigTest;

    // A sandbox without io_uring cannot run this test.
    if (!testRingAvailable()) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    const listener = try address.listen(std.testing.io, .{});
    const port = listener.socket.address.getPort();

    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);
    const thread = try std.Thread.spawn(.{}, workerMain, .{WorkerCtx{
        .config = testConfig("127.0.0.1", port, &logger),
        .opts = .{},
        .listener = listener,
        .allocator = std.testing.allocator,
        .worker_id = 0,
        .stop = &stop,
        .failed = &failed,
    }});

    const client_address = try std.Io.net.IpAddress.parse("127.0.0.1", port);
    const client = try client_address.connect(std.testing.io, .{ .mode = .stream });

    var msg: [1024]u8 = undefined;
    var len = try builder.buildMessage(&msg, "CLIENT", "ZIX", 1, msg_type.Logon, &.{});
    len += try builder.buildMessage(msg[len..], "CLIENT", "ZIX", 2, msg_type.Logout, &.{});

    var write_buf: [64]u8 = undefined;
    var stream_writer = client.writer(std.testing.io, &write_buf);
    const sent = stream_writer.interface.writeAll(msg[0..len]);
    const flushed = stream_writer.interface.flush();

    var out: [wire.MAX_MSG_SIZE]u8 = undefined;
    var stream_reader = client.reader(std.testing.io, &out);
    const reader = &stream_reader.interface;
    while (true) {
        reader.fillMore() catch |err| switch (err) {
            error.EndOfStream => break,
            else => break,
        };
    }

    client.close(std.testing.io);
    stop.store(true, .release);
    thread.join();

    try sent;
    try flushed;
    try std.testing.expect(!failed.load(.acquire));
    const replies = std.mem.count(u8, reader.buffered(), "8=FIX.4.2");
    try std.testing.expectEqual(@as(usize, 2), replies);
}

