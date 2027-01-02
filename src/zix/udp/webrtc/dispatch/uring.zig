//! ZIX Webrtc dispatch uring
//!
//! ### file: src/zix/udp/webrtc/dispatch/uring.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The .URING model: one SO_REUSEPORT worker per CPU, each on its own io_uring with a pool of
//! receives in flight.
//!
//! ### note:
//!
//! - A worker without a usable ring runs the epoll loop instead.
//! - No CPU steering of the reuseport group, for the reason epoll.zig gives.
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
const HandlerFn = @import("../handler.zig").HandlerFn;
const Ring = @import("uring/Ring.zig");
const ServerConfig = @import("../ServerConfig.zig");
const WorkerCtx = @import("WorkerCtx.zig");
const cpu_affinity = @import("../../../multiplexers/cpu_affinity.zig");
const epoll = @import("epoll.zig");
const group = @import("group.zig");
const log = @import("../log.zig");
const socket = @import("../../datagram/socket.zig");

// --------------------------------------------------------- //
// Private:

const IS_LINUX = builtin.target.os.tag == .linux;

/// Map a group error onto the same condition of this module.
fn groupError(err: group.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_Group_ParseFailed => Error.ZixWebrtc_Uring_ParseFailed,
        error.ZixWebrtc_Group_SocketFailed => Error.ZixWebrtc_Uring_SocketFailed,
        error.ZixWebrtc_Group_ReusePortFailed => Error.ZixWebrtc_Uring_ReusePortFailed,
        error.ZixWebrtc_Group_BindFailed => Error.ZixWebrtc_Uring_BindFailed,
        error.ZixWebrtc_Group_OutOfMemory => Error.ZixWebrtc_Uring_OutOfMemory,
        error.ZixWebrtc_Group_SpawnFailed => Error.ZixWebrtc_Uring_SpawnFailed,
        error.ZixWebrtc_Group_SetupFailed => Error.ZixWebrtc_Uring_SetupFailed,
    };
}

/// Serve on ring until the group stops.
fn serveRing(comptime handler: HandlerFn, ctx: WorkerCtx, ring: *Ring) void {
    ring.prime();

    while (!ctx.stopped()) {
        if (!ring.pass(handler)) return ctx.failSetup();
    }
}

/// One io_uring worker: serve ctx.fd until the group stops. Closes ctx.fd before it returns.
fn serveWorker(comptime handler: HandlerFn, ctx: WorkerCtx) void {
    cpu_affinity.pinToCpu(ctx.worker_id);

    var ring = Ring.init(ctx.config, ctx.fd) catch |err| {
        log.logSystem(
            ctx.config,
            .WARN,
            "uring worker {d} could not start ({s}), falling back to epoll",
            .{ ctx.worker_id, @errorName(err) },
        );

        return epoll.serveWorker(handler, ctx);
    };

    serveRing(handler, ctx, &ring);

    ring.deinit();
    socket.close(ctx.fd);
}

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// The target is not Linux
    ZixWebrtc_Uring_DispatchModelUnsupported,
    /// E.Q.: error.ZixWebrtc_Group_ParseFailed
    ZixWebrtc_Uring_ParseFailed,
    /// E.Q.: error.ZixWebrtc_Group_SocketFailed
    ZixWebrtc_Uring_SocketFailed,
    /// E.Q.: error.ZixWebrtc_Group_ReusePortFailed
    ZixWebrtc_Uring_ReusePortFailed,
    /// E.Q.: error.ZixWebrtc_Group_BindFailed
    ZixWebrtc_Uring_BindFailed,
    /// E.Q.: error.ZixWebrtc_Group_OutOfMemory
    ZixWebrtc_Uring_OutOfMemory,
    /// E.Q.: error.ZixWebrtc_Group_SpawnFailed
    ZixWebrtc_Uring_SpawnFailed,
    /// E.Q.: error.ZixWebrtc_Group_SetupFailed
    ZixWebrtc_Uring_SetupFailed,
};

/// Serve with one worker per CPU, or per config.workers when non-zero.
///
/// Note:
/// - max_peers counts per worker: N workers hold up to N * max_peers.
///
/// Param:
/// handler - comptime HandlerFn
/// config - ServerConfig (already validated by the server)
///
/// Return:
/// - void when every worker stops cleanly
/// - Error.ZixWebrtc_Uring_DispatchModelUnsupported when the target is not Linux
/// - Error.ZixWebrtc_Uring_ParseFailed, Error.ZixWebrtc_Uring_SocketFailed,
///   Error.ZixWebrtc_Uring_ReusePortFailed, Error.ZixWebrtc_Uring_BindFailed when a bind fails
/// - Error.ZixWebrtc_Uring_OutOfMemory when the tables cannot be allocated
/// - Error.ZixWebrtc_Uring_SpawnFailed when a thread cannot start
/// - Error.ZixWebrtc_Uring_SetupFailed when a worker loop cannot set up or run
pub fn run(comptime handler: HandlerFn, config: ServerConfig) Error!void {
    if (comptime !IS_LINUX) return Error.ZixWebrtc_Uring_DispatchModelUnsupported;

    const body = struct {
        fn serve(ctx: WorkerCtx) void {
            serveWorker(handler, ctx);
        }
    };

    return group.run(config, "io_uring", body.serve) catch |err| groupError(err);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const Logger = @import("../../../logger/Logger.zig");
const TestPeer = @import("TestPeer.zig");
const bind = @import("bind.zig");
const test_support = @import("test_support.zig");

const TEST_PORT: u16 = 19093;

test "zix webrtc dispatch: uring, one session echoes over a real socket" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{ .console = .OFF });
    defer logger.deinit();

    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, TEST_PORT);
    config.logger = &logger;

    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);
    const ctx: WorkerCtx = .{
        .config = config,
        .fd = try bind.worker(config),
        .worker_id = 0,
        .stop = &stop,
        .failed = &failed,
    };

    const serving = try std.Thread.spawn(.{}, serveWorker, .{ test_support.echoHandler, ctx });
    defer serving.join();
    defer stop.store(true, .release);

    var peer = try TestPeer.init(test_support.PEER_UFRAG);
    defer peer.deinit();

    try peer.roundTrip(TEST_PORT, "over io_uring");

    try std.testing.expectEqualStrings("over io_uring", peer.heard());
    try std.testing.expect(!failed.load(.acquire));
}

test "zix webrtc dispatch: uring, a worker without memory fails the group" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{ .console = .OFF });
    defer logger.deinit();

    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, TEST_PORT);
    config.logger = &logger;

    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);
    const fd = try bind.worker(config);
    config.allocator = std.testing.failing_allocator;

    serveWorker(test_support.noopHandler, .{
        .config = config,
        .fd = fd,
        .worker_id = 0,
        .stop = &stop,
        .failed = &failed,
    });

    try std.testing.expect(failed.load(.acquire));
    try std.testing.expect(stop.load(.acquire));
}

test "zix webrtc dispatch: uring, a malformed address is ParseFailed" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{ .console = .OFF });
    defer logger.deinit();

    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, TEST_PORT);
    config.logger = &logger;
    config.ip = "not an address";

    try std.testing.expectError(
        Error.ZixWebrtc_Uring_ParseFailed,
        run(test_support.noopHandler, config),
    );
}

test "zix webrtc dispatch: uring, run off linux is refused" {
    if (comptime IS_LINUX) return error.SkipZigTest;

    var tls = try test_support.tlsContext();

    try std.testing.expectError(
        Error.ZixWebrtc_Uring_DispatchModelUnsupported,
        run(test_support.noopHandler, test_support.serverConfig(&tls, TEST_PORT)),
    );
}

