//! ZIX Webrtc dispatch epoll
//!
//! ### file: src/zix/udp/webrtc/dispatch/epoll.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The .EPOLL model: one SO_REUSEPORT worker per CPU, each waiting in epoll_wait for a datagram
//! or the soonest deadline of its peers.
//!
//! ### note:
//!
//! No CPU steering of the reuseport group, unlike the raw UDP and HTTP/3 engines. Steering picks
//! the worker by receiving CPU, which could split one peer over two workers.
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
const Listener = @import("epoll/Listener.zig");
const ServerConfig = @import("../ServerConfig.zig");
const WorkerCtx = @import("WorkerCtx.zig");
const cpu_affinity = @import("../../../multiplexers/cpu_affinity.zig");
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
        error.ZixWebrtc_Group_ParseFailed => Error.ZixWebrtc_Epoll_ParseFailed,
        error.ZixWebrtc_Group_SocketFailed => Error.ZixWebrtc_Epoll_SocketFailed,
        error.ZixWebrtc_Group_ReusePortFailed => Error.ZixWebrtc_Epoll_ReusePortFailed,
        error.ZixWebrtc_Group_BindFailed => Error.ZixWebrtc_Epoll_BindFailed,
        error.ZixWebrtc_Group_OutOfMemory => Error.ZixWebrtc_Epoll_OutOfMemory,
        error.ZixWebrtc_Group_SpawnFailed => Error.ZixWebrtc_Epoll_SpawnFailed,
        error.ZixWebrtc_Group_SetupFailed => Error.ZixWebrtc_Epoll_SetupFailed,
    };
}

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// The target is not Linux
    ZixWebrtc_Epoll_DispatchModelUnsupported,
    /// E.Q.: error.ZixWebrtc_Group_ParseFailed
    ZixWebrtc_Epoll_ParseFailed,
    /// E.Q.: error.ZixWebrtc_Group_SocketFailed
    ZixWebrtc_Epoll_SocketFailed,
    /// E.Q.: error.ZixWebrtc_Group_ReusePortFailed
    ZixWebrtc_Epoll_ReusePortFailed,
    /// E.Q.: error.ZixWebrtc_Group_BindFailed
    ZixWebrtc_Epoll_BindFailed,
    /// E.Q.: error.ZixWebrtc_Group_OutOfMemory
    ZixWebrtc_Epoll_OutOfMemory,
    /// E.Q.: error.ZixWebrtc_Group_SpawnFailed
    ZixWebrtc_Epoll_SpawnFailed,
    /// E.Q.: error.ZixWebrtc_Group_SetupFailed
    ZixWebrtc_Epoll_SetupFailed,
};

/// One epoll worker: serve ctx.fd until the group stops.
///
/// Note:
/// - Public for the .URING worker, which runs this loop when it has no usable ring.
/// - Closes ctx.fd before it returns.
///
/// Param:
/// handler - comptime HandlerFn
/// ctx - WorkerCtx
///
/// Return:
/// - void
pub fn serveWorker(comptime handler: HandlerFn, ctx: WorkerCtx) void {
    defer socket.close(ctx.fd);

    cpu_affinity.pinToCpu(ctx.worker_id);

    var listener = Listener.init(ctx.config, ctx.fd) catch |err| {
        log.logSystem(
            ctx.config,
            .ERROR,
            "epoll worker {d} could not start ({s})",
            .{ ctx.worker_id, @errorName(err) },
        );

        return ctx.failSetup();
    };
    defer listener.deinit();

    while (!ctx.stopped()) {
        if (!listener.pass(handler)) return ctx.failSetup();
    }
}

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
/// - Error.ZixWebrtc_Epoll_DispatchModelUnsupported when the target is not Linux
/// - Error.ZixWebrtc_Epoll_ParseFailed, Error.ZixWebrtc_Epoll_SocketFailed,
///   Error.ZixWebrtc_Epoll_ReusePortFailed, Error.ZixWebrtc_Epoll_BindFailed when a bind fails
/// - Error.ZixWebrtc_Epoll_OutOfMemory when the tables cannot be allocated
/// - Error.ZixWebrtc_Epoll_SpawnFailed when a thread cannot start
/// - Error.ZixWebrtc_Epoll_SetupFailed when a worker loop cannot set up or run
pub fn run(comptime handler: HandlerFn, config: ServerConfig) Error!void {
    if (comptime !IS_LINUX) return Error.ZixWebrtc_Epoll_DispatchModelUnsupported;

    const body = struct {
        fn serve(ctx: WorkerCtx) void {
            serveWorker(handler, ctx);
        }
    };

    return group.run(config, "epoll", body.serve) catch |err| groupError(err);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const Logger = @import("../../../logger/Logger.zig");
const TestPeer = @import("TestPeer.zig");
const bind = @import("bind.zig");
const test_support = @import("test_support.zig");

const TEST_PORT: u16 = 19092;

test "zix webrtc dispatch: epoll, one session echoes over a real socket" {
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

    try peer.roundTrip(TEST_PORT, "over epoll");

    try std.testing.expectEqualStrings("over epoll", peer.heard());
    try std.testing.expect(!failed.load(.acquire));
}

test "zix webrtc dispatch: epoll, a worker without memory fails the group" {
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

test "zix webrtc dispatch: epoll, a malformed address is ParseFailed" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{ .console = .OFF });
    defer logger.deinit();

    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, TEST_PORT);
    config.logger = &logger;
    config.ip = "not an address";

    try std.testing.expectError(
        Error.ZixWebrtc_Epoll_ParseFailed,
        run(test_support.noopHandler, config),
    );
}

test "zix webrtc dispatch: epoll, run off linux is refused" {
    if (comptime IS_LINUX) return error.SkipZigTest;

    var tls = try test_support.tlsContext();

    try std.testing.expectError(
        Error.ZixWebrtc_Epoll_DispatchModelUnsupported,
        run(test_support.noopHandler, test_support.serverConfig(&tls, TEST_PORT)),
    );
}

