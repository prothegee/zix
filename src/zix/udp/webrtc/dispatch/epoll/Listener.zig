//! ZIX Webrtc dispatch epoll Listener
//!
//! ### file: src/zix/udp/webrtc/dispatch/epoll/Listener.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One .EPOLL worker at work: its epoll descriptor, its receive batch, and the peers it holds.
//!
//! ### note:
//!
//! Borrows the socket, the worker that bound it closes it.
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
const linux = std.os.linux;
const HandlerFn = @import("../../handler.zig").HandlerFn;
const RecvBatch = @import("../../../datagram/RecvBatch.zig");
const ServerConfig = @import("../../ServerConfig.zig");
const Worker = @import("../Worker.zig");
const address = @import("../../../datagram/address.zig");
const clock = @import("../../clock.zig");
const log = @import("../../log.zig");

// --------------------------------------------------------- //
// Fields:

fd: std.posix.socket_t,
epfd: i32,
rx: RecvBatch,
worker: Worker,

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// Datagrams one recvmmsg call may bring back.
const RECV_BATCH: usize = 32;

/// Datagrams one wake may drain, so a flood still lets the deadlines run.
const MAX_DRAIN_PER_WAKE: usize = 1024;

/// Map a worker error onto the same condition of this module.
fn workerError(err: Worker.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_Worker_OutOfMemory => Error.ZixWebrtc_Listener_OutOfMemory,
        error.ZixWebrtc_Worker_SendFailed => Error.ZixWebrtc_Listener_SendFailed,
        error.ZixWebrtc_Worker_NoSigningKey => Error.ZixWebrtc_Listener_NoSigningKey,
    };
}

/// Map a receive batch error onto the same condition of this module.
fn recvBatchError(err: RecvBatch.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixUdp_RecvBatch_OutOfMemory => Error.ZixWebrtc_Listener_OutOfMemory,
        error.ZixUdp_RecvBatch_RecvFailed => Error.ZixWebrtc_Listener_RecvFailed,
    };
}

/// An epoll descriptor watching fd for reads.
fn watch(fd: std.posix.socket_t) Error!i32 {
    const created = linux.epoll_create1(linux.EPOLL.CLOEXEC);
    switch (linux.errno(created)) {
        .SUCCESS => {},
        else => return Error.ZixWebrtc_Listener_EpollFailed,
    }

    const epfd: i32 = @intCast(created);
    var event = linux.epoll_event{
        .events = linux.EPOLL.IN,
        .data = .{ .fd = fd },
    };

    switch (linux.errno(linux.epoll_ctl(epfd, linux.EPOLL.CTL_ADD, fd, &event))) {
        .SUCCESS => return epfd,
        else => {
            _ = linux.close(epfd);

            return Error.ZixWebrtc_Listener_EpollFailed;
        },
    }
}

/// Give datagram index of the batch to its peer.
fn deliver(self: *Self, comptime handler: HandlerFn, index: usize, now_ms: u64) void {
    // A cut datagram fails every check below, so it is not worth a peer's time.
    if (self.rx.hdrs[index].hdr.flags & linux.MSG.TRUNC != 0) {
        log.logPeer(
            self.worker.config,
            .WARN,
            "dropped a datagram larger than max_recv_buf ({d})",
            .{self.worker.config.max_recv_buf},
        );

        return;
    }

    const received = self.rx.get(index);

    self.worker.serve(handler, address.sockaddr6ToIp(received.from), received.data, now_ms);
}

/// Empty the kernel receive queue, sending the replies after every batch.
fn drainReady(self: *Self, comptime handler: HandlerFn, now_ms: u64) void {
    var drained: usize = 0;

    while (drained < MAX_DRAIN_PER_WAKE) {
        const count = self.rx.recvNow(self.fd) catch |err| switch (err) {
            error.ZixUdp_RecvBatch_RecvFailed,
            error.ZixUdp_RecvBatch_OutOfMemory,
            => {
                log.logPeer(
                    self.worker.config,
                    .WARN,
                    "receive error: {s}",
                    .{@errorName(err)},
                );

                return;
            },
        };
        if (count == 0) return;

        for (0..count) |index| self.deliver(handler, index, now_ms);

        self.worker.flush();
        drained += count;
    }
}

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// E.Q.: error.ZixWebrtc_Worker_OutOfMemory, error.ZixUdp_RecvBatch_OutOfMemory
    ZixWebrtc_Listener_OutOfMemory,
    /// E.Q.: error.ZixWebrtc_Worker_SendFailed
    ZixWebrtc_Listener_SendFailed,
    /// E.Q.: error.ZixUdp_RecvBatch_RecvFailed
    ZixWebrtc_Listener_RecvFailed,
    /// E.Q.: error.ZixWebrtc_Worker_NoSigningKey
    ZixWebrtc_Listener_NoSigningKey,
    /// The kernel refused the epoll descriptor or the watch
    ZixWebrtc_Listener_EpollFailed,
};

/// Watch fd and allocate what the worker needs.
///
/// Param:
/// config - ServerConfig (already validated by the server)
/// fd - std.posix.socket_t (bound socket, the caller closes it after deinit)
///
/// Return:
/// - Self
/// - Error.ZixWebrtc_Listener_OutOfMemory, Error.ZixWebrtc_Listener_NoSigningKey,
///   Error.ZixWebrtc_Listener_EpollFailed
pub fn init(config: ServerConfig, fd: std.posix.socket_t) Error!Self {
    const epfd = try watch(fd);
    errdefer _ = linux.close(epfd);

    var rx = RecvBatch.init(
        config.allocator,
        RECV_BATCH,
        config.max_recv_buf,
    ) catch |err| return recvBatchError(err);
    errdefer rx.deinit();

    return .{
        .fd = fd,
        .epfd = epfd,
        .rx = rx,
        .worker = Worker.initDescriptor(config, fd) catch |err| return workerError(err),
    };
}

pub fn deinit(self: *Self) void {
    self.worker.deinit();
    self.rx.deinit();
    _ = linux.close(self.epfd);
}

/// One trip round the loop: wait, drain what arrived, then run the deadlines that came due.
///
/// Param:
/// handler - comptime HandlerFn
///
/// Return:
/// - bool (false when the epoll descriptor itself failed)
pub fn pass(self: *Self, comptime handler: HandlerFn) bool {
    const io = self.worker.config.io;
    const wait_ms = self.worker.waitMs(clock.nowMs(io));
    const budget_ms: i32 = @intCast(@min(wait_ms, std.math.maxInt(i32)));

    var events: [1]linux.epoll_event = undefined;
    const ready = linux.epoll_wait(self.epfd, &events, events.len, budget_ms);
    switch (linux.errno(ready)) {
        .SUCCESS => {},
        .INTR => return true,
        else => return false,
    }

    const now_ms = clock.nowMs(io);

    if (ready > 0) self.drainReady(handler, now_ms);
    if (ready == 0 or self.worker.sweepDue(now_ms)) self.worker.sweep(handler, now_ms);

    self.worker.flush();

    return true;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const bind = @import("../bind.zig");
const socket = @import("../../../datagram/socket.zig");
const test_support = @import("../test_support.zig");

const TEST_PORT: u16 = 19095;

test "zix webrtc dispatch: Listener, a pass with nothing to read returns" {
    var tls = try test_support.tlsContext();
    const config = test_support.serverConfig(&tls, TEST_PORT);
    const fd = try bind.worker(config);
    defer socket.close(fd);

    var listener = try Self.init(config, fd);
    defer listener.deinit();

    try std.testing.expect(listener.pass(test_support.noopHandler));
    try std.testing.expectEqual(@as(usize, 0), listener.worker.peers.live);
}

test "zix webrtc dispatch: Listener, a datagram past max_recv_buf opens no peer" {
    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, TEST_PORT);
    config.max_recv_buf = 64;
    const fd = try bind.worker(config);
    defer socket.close(fd);

    var listener = try Self.init(config, fd);
    defer listener.deinit();

    const local = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    const sender = try local.bind(std.testing.io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
    defer sender.close(std.testing.io);

    const server = try std.Io.net.IpAddress.parse("127.0.0.1", TEST_PORT);
    const large: [65]u8 = @splat(0x16);
    try sender.send(std.testing.io, &server, &large);

    try std.testing.expect(listener.pass(test_support.noopHandler));
    try std.testing.expectEqual(@as(usize, 0), listener.worker.peers.live);

    try sender.send(std.testing.io, &server, large[0..64]);

    try std.testing.expect(listener.pass(test_support.noopHandler));
    try std.testing.expectEqual(@as(usize, 1), listener.worker.peers.live);
}

test "zix webrtc dispatch: Listener, a closed epoll descriptor ends the loop" {
    var tls = try test_support.tlsContext();
    const config = test_support.serverConfig(&tls, TEST_PORT);
    const fd = try bind.worker(config);
    defer socket.close(fd);

    var listener = try Self.init(config, fd);
    defer listener.deinit();

    const epfd = listener.epfd;
    defer listener.epfd = epfd;
    listener.epfd = -1;

    try std.testing.expect(!listener.pass(test_support.noopHandler));
}

test "zix webrtc dispatch: Listener, init without memory leaks nothing" {
    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, TEST_PORT);
    const fd = try bind.worker(config);
    defer socket.close(fd);

    config.allocator = std.testing.failing_allocator;

    try std.testing.expectError(
        Error.ZixWebrtc_Listener_OutOfMemory,
        Self.init(config, fd),
    );
}

