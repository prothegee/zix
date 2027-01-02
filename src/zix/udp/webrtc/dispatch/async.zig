//! ZIX Webrtc dispatch async
//!
//! ### file: src/zix/udp/webrtc/dispatch/async.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The .ASYNC model: one socket, one thread, one worker, on every target with a socket poll.
//!
//! ### note:
//!
//! - The wait is bounded by the soonest peer deadline. A loop that parks in receive could never
//!   send a lost DTLS flight again.
//! - Windows has no socket poll in this tree yet, so the model refuses to run there.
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
const ServerConfig = @import("../ServerConfig.zig");
const Worker = @import("Worker.zig");
const bind = @import("bind.zig");
const clock = @import("../clock.zig");
const log = @import("../log.zig");
const socket_poll = @import("../../../utils/socket/poll.zig");

// --------------------------------------------------------- //
// Private:

/// Map a bind error onto the same condition of this module.
fn bindError(err: bind.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_Bind_ParseFailed => Error.ZixWebrtc_Async_ParseFailed,
        error.ZixWebrtc_Bind_SocketFailed => Error.ZixWebrtc_Async_SocketFailed,
        error.ZixWebrtc_Bind_ReusePortFailed => Error.ZixWebrtc_Async_ReusePortFailed,
        error.ZixWebrtc_Bind_BindFailed => Error.ZixWebrtc_Async_BindFailed,
    };
}

/// Map a worker error onto the same condition of this module.
fn workerError(err: Worker.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_Worker_OutOfMemory => Error.ZixWebrtc_Async_OutOfMemory,
        error.ZixWebrtc_Worker_SendFailed => Error.ZixWebrtc_Async_SendFailed,
        error.ZixWebrtc_Worker_NoSigningKey => Error.ZixWebrtc_Async_NoSigningKey,
    };
}

/// Map a poll error onto the same condition of this module.
fn pollError(err: socket_poll.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixUtils_SocketPoll_Failed => Error.ZixWebrtc_Async_PollFailed,
        error.ZixUtils_SocketPoll_Unsupported => Error.ZixWebrtc_Async_PollUnsupported,
    };
}

/// Take one datagram off the socket and give it to its peer. False when config.io cancels.
fn receiveOne(
    comptime handler: HandlerFn,
    worker: *Worker,
    socket: std.Io.net.Socket,
    recv_buf: []u8,
    now_ms: u64,
) bool {
    const config = worker.config;
    const message = socket.receive(config.io, recv_buf) catch |err| switch (err) {
        error.Canceled => return false,
        else => {
            log.logPeer(config, .ERROR, "receive error: {s}", .{@errorName(err)});

            return true;
        },
    };

    // A cut datagram fails every check below, so it is not worth a peer's time.
    if (message.flags.trunc) {
        log.logPeer(
            config,
            .WARN,
            "dropped a datagram larger than max_recv_buf ({d})",
            .{config.max_recv_buf},
        );

        return true;
    }

    worker.serve(handler, message.from, message.data, now_ms);

    return true;
}

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// E.Q.: error.ZixWebrtc_Bind_ParseFailed
    ZixWebrtc_Async_ParseFailed,
    /// E.Q.: error.ZixWebrtc_Bind_SocketFailed
    ZixWebrtc_Async_SocketFailed,
    /// E.Q.: error.ZixWebrtc_Bind_ReusePortFailed
    ZixWebrtc_Async_ReusePortFailed,
    /// E.Q.: error.ZixWebrtc_Bind_BindFailed
    ZixWebrtc_Async_BindFailed,
    /// E.Q.: error.ZixWebrtc_Worker_OutOfMemory
    ZixWebrtc_Async_OutOfMemory,
    /// E.Q.: error.ZixWebrtc_Worker_SendFailed
    ZixWebrtc_Async_SendFailed,
    /// E.Q.: error.ZixWebrtc_Worker_NoSigningKey
    ZixWebrtc_Async_NoSigningKey,
    /// E.Q.: error.ZixUtils_SocketPoll_Failed
    ZixWebrtc_Async_PollFailed,
    /// This target has no socket poll
    /// E.Q.: error.ZixUtils_SocketPoll_Unsupported
    ZixWebrtc_Async_PollUnsupported,
};

/// Serve on the calling thread until config.io cancels the loop.
///
/// Param:
/// handler - comptime HandlerFn
/// config - ServerConfig (already validated by the server)
///
/// Return:
/// - void when config.io cancels the loop
/// - Error.ZixWebrtc_Async_ParseFailed, Error.ZixWebrtc_Async_BindFailed when the bind fails
/// - Error.ZixWebrtc_Async_OutOfMemory when a buffer cannot be allocated
/// - Error.ZixWebrtc_Async_PollFailed when the socket cannot be polled
/// - Error.ZixWebrtc_Async_PollUnsupported on Windows
pub fn run(comptime handler: HandlerFn, config: ServerConfig) Error!void {
    if (comptime builtin.target.os.tag == .windows) return Error.ZixWebrtc_Async_PollUnsupported;

    const io = config.io;

    const socket = bind.portable(config) catch |err| return bindError(err);
    defer socket.close(io);

    var worker = Worker.initSocket(config, socket) catch |err| return workerError(err);
    defer worker.deinit();

    const recv_buf = config.allocator.alloc(u8, config.max_recv_buf) catch |err| switch (err) {
        error.OutOfMemory => return Error.ZixWebrtc_Async_OutOfMemory,
    };
    defer config.allocator.free(recv_buf);

    log.logSystem(
        config,
        .INFO,
        "listening on {s}:{d} (single worker)",
        .{ config.ip, config.port },
    );

    while (true) {
        io.checkCancel() catch |err| switch (err) {
            error.Canceled => return,
        };

        const budget_ms = worker.waitMs(clock.nowMs(io));
        const ready = socket_poll.waitReady(
            socket.handle,
            socket_poll.READABLE,
            budget_ms,
        ) catch |err| return pollError(err);

        const now_ms = clock.nowMs(io);

        if (ready and !receiveOne(handler, &worker, socket, recv_buf, now_ms)) return;

        if (!ready or worker.sweepDue(now_ms)) worker.sweep(handler, now_ms);

        worker.flush();
    }
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const Logger = @import("../../../logger/Logger.zig");
const TestPeer = @import("TestPeer.zig");
const test_support = @import("test_support.zig");

const TEST_PORT: u16 = 19091;

fn testRun(config: ServerConfig) Error!void {
    return run(test_support.echoHandler, config);
}

test "zix webrtc dispatch: async, one session echoes over a real socket" {
    if (comptime builtin.target.os.tag == .windows) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{ .console = .OFF });
    defer logger.deinit();

    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, TEST_PORT);
    config.logger = &logger;

    var serving = try std.testing.io.concurrent(testRun, .{config});
    errdefer serving.cancel(std.testing.io) catch |err| switch (err) {
        // The test already failed with its own error.
        else => {},
    };

    var peer = try TestPeer.init(test_support.PEER_UFRAG);
    defer peer.deinit();

    try peer.roundTrip(TEST_PORT, "over async");
    try std.testing.expectEqualStrings("over async", peer.heard());

    try serving.cancel(std.testing.io);
}

test "zix webrtc dispatch: async, a malformed address is ParseFailed" {
    if (comptime builtin.target.os.tag == .windows) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{ .console = .OFF });
    defer logger.deinit();

    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, TEST_PORT);
    config.logger = &logger;
    config.ip = "not an address";

    try std.testing.expectError(Error.ZixWebrtc_Async_ParseFailed, testRun(config));
}

test "zix webrtc dispatch: async, windows is refused" {
    if (comptime builtin.target.os.tag != .windows) return error.SkipZigTest;

    var tls = try test_support.tlsContext();
    const config = test_support.serverConfig(&tls, TEST_PORT);

    try std.testing.expectError(Error.ZixWebrtc_Async_PollUnsupported, testRun(config));
}

