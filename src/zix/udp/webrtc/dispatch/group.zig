//! ZIX Webrtc dispatch group
//!
//! ### file: src/zix/udp/webrtc/dispatch/group.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Runs one .EPOLL or .URING worker group: binds a socket per worker, starts the threads, and
//! waits for them.
//!
//! ### note:
//!
//! Every socket binds before the first worker starts, so a failed bind leaves nothing serving.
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
const ServerConfig = @import("../ServerConfig.zig");
const WorkerCtx = @import("WorkerCtx.zig");
const bind = @import("bind.zig");
const cpu_affinity = @import("../../../multiplexers/cpu_affinity.zig");
const log = @import("../log.zig");
const socket = @import("../../datagram/socket.zig");

// --------------------------------------------------------- //
// Private:

/// Map a bind error onto the same condition of this module.
fn bindError(err: bind.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_Bind_ParseFailed => Error.ZixWebrtc_Group_ParseFailed,
        error.ZixWebrtc_Bind_SocketFailed => Error.ZixWebrtc_Group_SocketFailed,
        error.ZixWebrtc_Bind_ReusePortFailed => Error.ZixWebrtc_Group_ReusePortFailed,
        error.ZixWebrtc_Bind_BindFailed => Error.ZixWebrtc_Group_BindFailed,
    };
}

/// Workers to start: the configured count, or one per usable CPU.
fn workerCount(config: ServerConfig) usize {
    if (config.workers != 0) return config.workers;

    return @max(cpu_affinity.availableCpuCount(), 1);
}

fn closeSockets(fds: []const std.posix.socket_t) void {
    for (fds) |fd| socket.close(fd);
}

/// Bind one SO_REUSEPORT socket per entry of fds.
fn bindAll(config: ServerConfig, fds: []std.posix.socket_t) Error!void {
    for (fds, 0..) |*fd, bound| {
        fd.* = bind.worker(config) catch |err| {
            closeSockets(fds[0..bound]);

            return bindError(err);
        };
    }
}

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// E.Q.: error.ZixWebrtc_Bind_ParseFailed
    ZixWebrtc_Group_ParseFailed,
    /// E.Q.: error.ZixWebrtc_Bind_SocketFailed
    ZixWebrtc_Group_SocketFailed,
    /// E.Q.: error.ZixWebrtc_Bind_ReusePortFailed
    ZixWebrtc_Group_ReusePortFailed,
    /// E.Q.: error.ZixWebrtc_Bind_BindFailed
    ZixWebrtc_Group_BindFailed,
    /// No memory for the socket or thread tables
    ZixWebrtc_Group_OutOfMemory,
    /// A worker thread could not start
    ZixWebrtc_Group_SpawnFailed,
    /// A worker failed to set up or run its loop
    ZixWebrtc_Group_SetupFailed,
};

/// Run one thread per worker until every one of them returns.
///
/// Param:
/// config - ServerConfig (already validated by the server)
/// model - []const u8 (comptime name of the loop, for the log line)
/// serveWorker - comptime fn (WorkerCtx) void (the loop, it closes ctx.fd)
///
/// Return:
/// - void when every worker stops cleanly
/// - Error.ZixWebrtc_Group_ParseFailed, Error.ZixWebrtc_Group_SocketFailed,
///   Error.ZixWebrtc_Group_ReusePortFailed, Error.ZixWebrtc_Group_BindFailed when a bind fails
/// - Error.ZixWebrtc_Group_OutOfMemory when the tables cannot be allocated
/// - Error.ZixWebrtc_Group_SpawnFailed when a thread cannot start
/// - Error.ZixWebrtc_Group_SetupFailed when a worker loop cannot set up or run
pub fn run(
    config: ServerConfig,
    comptime model: []const u8,
    comptime serveWorker: fn (WorkerCtx) void,
) Error!void {
    const allocator = config.allocator;
    const workers = workerCount(config);

    const fds = allocator.alloc(std.posix.socket_t, workers) catch |err| switch (err) {
        error.OutOfMemory => return Error.ZixWebrtc_Group_OutOfMemory,
    };
    defer allocator.free(fds);

    const threads = allocator.alloc(std.Thread, workers) catch |err| switch (err) {
        error.OutOfMemory => return Error.ZixWebrtc_Group_OutOfMemory,
    };
    defer allocator.free(threads);

    try bindAll(config, fds);

    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);

    for (fds, 0..) |fd, spawned| {
        threads[spawned] = std.Thread.spawn(
            .{ .stack_size = config.worker_stack_size_bytes },
            serveWorker,
            .{WorkerCtx{
                .config = config,
                .fd = fd,
                .worker_id = spawned,
                .stop = &stop,
                .failed = &failed,
            }},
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

                return Error.ZixWebrtc_Group_SpawnFailed;
            },
        };
    }

    log.logSystem(
        config,
        .INFO,
        "listening on {s}:{d} ({d} workers, SO_REUSEPORT + " ++ model ++ ")",
        .{ config.ip, config.port, workers },
    );

    for (threads) |thread| thread.join();

    if (failed.load(.acquire)) return Error.ZixWebrtc_Group_SetupFailed;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const builtin = @import("builtin");
const Logger = @import("../../../logger/Logger.zig");

const IS_LINUX = builtin.target.os.tag == .linux;

/// The test binary links every module, so its thread-local storage alone is past 512 KiB.
const TEST_STACK_BYTES: usize = 2 * 1024 * 1024;

/// Workers that ran in the current test.
var test_ran = std.atomic.Value(usize).init(0);

fn testConfig(port: u16, logger: *Logger) ServerConfig {
    return .{
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        .ip = "127.0.0.1",
        .port = port,
        .dispatch_model = .EPOLL,
        .workers = 3,
        .worker_stack_size_bytes = TEST_STACK_BYTES,
        .logger = logger,
    };
}

fn testCleanWorker(ctx: WorkerCtx) void {
    defer socket.close(ctx.fd);

    _ = test_ran.fetchAdd(1, .monotonic);
}

/// Worker 0 fails its setup, the others wait for the stop flag.
fn testFailingWorker(ctx: WorkerCtx) void {
    defer socket.close(ctx.fd);

    if (ctx.worker_id == 0) return ctx.failSetup();

    while (!ctx.stopped()) std.Thread.yield() catch |err| switch (err) {
        else => continue,
    };
}

test "zix webrtc dispatch: group, run starts every configured worker" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{ .console = .OFF });
    defer logger.deinit();

    test_ran.store(0, .monotonic);
    try run(testConfig(19090, &logger), "test", testCleanWorker);

    try std.testing.expectEqual(@as(usize, 3), test_ran.load(.monotonic));
}

test "zix webrtc dispatch: group, one failed worker stops the group" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{ .console = .OFF });
    defer logger.deinit();

    try std.testing.expectError(
        Error.ZixWebrtc_Group_SetupFailed,
        run(testConfig(19090, &logger), "test", testFailingWorker),
    );
}

test "zix webrtc dispatch: group, a malformed address starts no worker" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{ .console = .OFF });
    defer logger.deinit();

    var config = testConfig(19090, &logger);
    config.ip = "not an address";
    test_ran.store(0, .monotonic);

    try std.testing.expectError(
        Error.ZixWebrtc_Group_ParseFailed,
        run(config, "test", testCleanWorker),
    );
    try std.testing.expectEqual(@as(usize, 0), test_ran.load(.monotonic));
}

test "zix webrtc dispatch: group, without memory nothing binds" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{ .console = .OFF });
    defer logger.deinit();

    var config = testConfig(19090, &logger);
    config.allocator = std.testing.failing_allocator;

    try std.testing.expectError(
        Error.ZixWebrtc_Group_OutOfMemory,
        run(config, "test", testCleanWorker),
    );
}

test "zix webrtc dispatch: group, zero workers means one per cpu" {
    var logger = try Logger.init(std.testing.allocator, .{ .console = .OFF });
    defer logger.deinit();

    var config = testConfig(19090, &logger);
    config.workers = 0;

    try std.testing.expect(workerCount(config) >= 1);
}

