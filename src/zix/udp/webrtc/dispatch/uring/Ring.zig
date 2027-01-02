//! ZIX Webrtc dispatch uring Ring
//!
//! ### file: src/zix/udp/webrtc/dispatch/uring/Ring.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One .URING worker at work: its ring, its receive slots, and the peers it holds.
//!
//! ### note:
//!
//! - Borrows the socket, the worker that bound it closes it.
//! - The kernel keeps pointers to the slots, so prime runs only once the value is in its final
//!   place.
//! - init belongs on the worker thread: SINGLE_ISSUER binds the ring to the thread that made it.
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
const IoUring = linux.IoUring;
const RecvBatch = @import("../../../datagram/RecvBatch.zig");
const ServerConfig = @import("../../ServerConfig.zig");
const Worker = @import("../Worker.zig");
const address = @import("../../../datagram/address.zig");
const clock = @import("../../clock.zig");
const log = @import("../../log.zig");

// --------------------------------------------------------- //
// Fields:

fd: std.posix.socket_t,
ring: IoUring,
/// Receive slots, one recvmsg in flight each.
slots: RecvBatch,
worker: Worker,

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// Receives in flight, so datagrams the kernel can fill at once.
const RECV_SLOTS: usize = 64;

/// Submission queue depth. Twice RECV_SLOTS, and a slot takes one entry, so it never fills.
const RING_ENTRIES: u16 = 2 * RECV_SLOTS;

/// Map a worker error onto the same condition of this module.
fn workerError(err: Worker.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_Worker_OutOfMemory => Error.ZixWebrtc_Ring_OutOfMemory,
        error.ZixWebrtc_Worker_SendFailed => Error.ZixWebrtc_Ring_SendFailed,
        error.ZixWebrtc_Worker_NoSigningKey => Error.ZixWebrtc_Ring_NoSigningKey,
    };
}

/// Map a receive batch error onto the same condition of this module.
fn recvBatchError(err: RecvBatch.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixUdp_RecvBatch_OutOfMemory => Error.ZixWebrtc_Ring_OutOfMemory,
        error.ZixUdp_RecvBatch_RecvFailed => Error.ZixWebrtc_Ring_RecvFailed,
    };
}

/// Create the ring, stepping down through the setup flags an older kernel lacks.
///
/// Note:
/// - A kernel without a timed wait (EXT_ARG, before 5.11) counts as no ring: the loop could not
///   wake for a deadline.
fn open() Error!IoUring {
    const flag_steps = [_]u32{
        linux.IORING_SETUP_SINGLE_ISSUER | linux.IORING_SETUP_DEFER_TASKRUN,
        linux.IORING_SETUP_COOP_TASKRUN,
        0,
    };

    for (flag_steps) |flags| {
        var ring = IoUring.init(RING_ENTRIES, flags) catch |err| switch (err) {
            // This kernel refuses these flags, try the next step.
            else => continue,
        };

        if (ring.features & linux.IORING_FEAT_EXT_ARG != 0) return ring;

        ring.deinit();

        break;
    }

    return Error.ZixWebrtc_Ring_Unavailable;
}

/// Put a receive on one slot.
fn arm(self: *Self, slot: usize) void {
    const msg = &self.slots.hdrs[slot].hdr;
    // recvmsg writes both back, so they are reset before the slot is used again.
    msg.namelen = address.SOCKADDR_IN6_LEN;
    msg.flags = 0;

    const sqe = self.ring.get_sqe() catch |err| switch (err) {
        error.SubmissionQueueFull => {
            log.logPeer(self.worker.config, .ERROR, "receive slot {d} is lost", .{slot});

            return;
        },
    };
    sqe.prep_recvmsg(self.fd, msg, 0);
    sqe.user_data = slot;
}

/// Submit the staged receives and wait up to budget_ms for one completion.
///
/// Return:
/// - bool (false when the ring itself failed)
fn wait(self: *Self, budget_ms: u32) bool {
    const submitted = self.ring.flush_sq();
    var deadline = linux.kernel_timespec{
        .sec = budget_ms / std.time.ms_per_s,
        .nsec = (budget_ms % std.time.ms_per_s) * std.time.ns_per_ms,
    };
    var wait_arg = linux.io_uring_getevents_arg{
        .sigmask = 0,
        .sigmask_sz = 0,
        .pad = 0,
        .ts = @intFromPtr(&deadline),
    };
    const rc = linux.syscall6(
        .io_uring_enter,
        @bitCast(@as(i64, self.ring.fd)),
        submitted,
        1,
        linux.IORING_ENTER_GETEVENTS | linux.IORING_ENTER_EXT_ARG,
        @intFromPtr(&wait_arg),
        @sizeOf(linux.io_uring_getevents_arg),
    );

    return switch (linux.errno(rc)) {
        // BUSY: the completion queue overflowed, reaping it clears that.
        .SUCCESS, .TIME, .INTR, .BUSY => true,
        else => false,
    };
}

/// Give one slot's datagram to its peer.
fn deliver(
    self: *Self,
    comptime handler: HandlerFn,
    slot: usize,
    len: usize,
    now_ms: u64,
) void {
    // A cut datagram fails every check below, so it is not worth a peer's time.
    if (self.slots.hdrs[slot].hdr.flags & linux.MSG.TRUNC != 0) {
        log.logPeer(
            self.worker.config,
            .WARN,
            "dropped a datagram larger than max_recv_buf ({d})",
            .{self.worker.config.max_recv_buf},
        );

        return;
    }

    const bytes = self.slots.data[slot * self.slots.slot_size ..][0..len];

    self.worker.serve(handler, address.sockaddr6ToIp(self.slots.names[slot]), bytes, now_ms);
}

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// E.Q.: error.ZixWebrtc_Worker_OutOfMemory, error.ZixUdp_RecvBatch_OutOfMemory
    ZixWebrtc_Ring_OutOfMemory,
    /// E.Q.: error.ZixWebrtc_Worker_SendFailed
    ZixWebrtc_Ring_SendFailed,
    /// E.Q.: error.ZixUdp_RecvBatch_RecvFailed
    ZixWebrtc_Ring_RecvFailed,
    /// E.Q.: error.ZixWebrtc_Worker_NoSigningKey
    ZixWebrtc_Ring_NoSigningKey,
    /// This machine has no io_uring with a timed wait
    ZixWebrtc_Ring_Unavailable,
};

/// Open the ring and allocate what the worker needs. Nothing is in flight yet.
///
/// Param:
/// config - ServerConfig (already validated by the server)
/// fd - std.posix.socket_t (bound socket, the caller closes it after deinit)
///
/// Return:
/// - Self
/// - Error.ZixWebrtc_Ring_Unavailable when the caller should run the epoll loop
/// - Error.ZixWebrtc_Ring_OutOfMemory, Error.ZixWebrtc_Ring_NoSigningKey
pub fn init(config: ServerConfig, fd: std.posix.socket_t) Error!Self {
    var ring = try open();
    errdefer ring.deinit();

    var slots = RecvBatch.init(
        config.allocator,
        RECV_SLOTS,
        config.max_recv_buf,
    ) catch |err| return recvBatchError(err);
    errdefer slots.deinit();

    return .{
        .fd = fd,
        .ring = ring,
        .slots = slots,
        .worker = Worker.initDescriptor(config, fd) catch |err| return workerError(err),
    };
}

pub fn deinit(self: *Self) void {
    // First, the kernel writes into the slots until the ring is gone.
    self.ring.deinit();

    self.slots.deinit();
    self.worker.deinit();
}

/// Put every slot in flight. Call once, when the value no longer moves.
pub fn prime(self: *Self) void {
    for (0..RECV_SLOTS) |slot| self.arm(slot);
}

/// One trip round the loop: submit, wait, serve what came in, then run the deadlines that came
/// due.
///
/// Param:
/// handler - comptime HandlerFn
///
/// Return:
/// - bool (false when the ring itself failed)
pub fn pass(self: *Self, comptime handler: HandlerFn) bool {
    const io = self.worker.config.io;
    if (!self.wait(self.worker.waitMs(clock.nowMs(io)))) return false;

    var cqes: [RECV_SLOTS]linux.io_uring_cqe = undefined;
    const reaped = self.ring.copy_cqes(&cqes, 0) catch |err| switch (err) {
        // Nothing reaped this round, the next wait retries.
        else => return true,
    };
    const now_ms = clock.nowMs(io);

    for (cqes[0..reaped]) |cqe| {
        const slot: usize = @intCast(cqe.user_data);

        // 0 is an empty datagram and below 0 a failed receive. The slot is armed again anyway.
        if (cqe.res > 0) self.deliver(handler, slot, @intCast(cqe.res), now_ms);

        self.arm(slot);
    }

    if (reaped == 0 or self.worker.sweepDue(now_ms)) self.worker.sweep(handler, now_ms);

    self.worker.flush();

    return true;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const bind = @import("../bind.zig");
const socket = @import("../../../datagram/socket.zig");
const test_support = @import("../test_support.zig");

const TEST_PORT: u16 = 19096;

/// A ring on fd, or a skipped test on a machine without io_uring.
fn testRing(config: ServerConfig, fd: std.posix.socket_t) !Self {
    return Self.init(config, fd) catch |err| switch (err) {
        error.ZixWebrtc_Ring_Unavailable => return error.SkipZigTest,
        else => return err,
    };
}

test "zix webrtc dispatch: Ring, a pass with nothing to read returns" {
    var tls = try test_support.tlsContext();
    const config = test_support.serverConfig(&tls, TEST_PORT);
    const fd = try bind.worker(config);
    defer socket.close(fd);

    var ring = try testRing(config, fd);
    defer ring.deinit();

    ring.prime();

    try std.testing.expect(ring.pass(test_support.noopHandler));
    try std.testing.expectEqual(@as(usize, 0), ring.worker.peers.live);
}

test "zix webrtc dispatch: Ring, prime fits every slot in the submission queue" {
    var tls = try test_support.tlsContext();
    const config = test_support.serverConfig(&tls, TEST_PORT);
    const fd = try bind.worker(config);
    defer socket.close(fd);

    var ring = try testRing(config, fd);
    defer ring.deinit();

    ring.prime();

    try std.testing.expectEqual(@as(u32, RECV_SLOTS), ring.ring.sq_ready());
}

test "zix webrtc dispatch: Ring, more datagrams than slots all reach a peer" {
    var tls = try test_support.tlsContext();
    const config = test_support.serverConfig(&tls, TEST_PORT);
    const fd = try bind.worker(config);
    defer socket.close(fd);

    var ring = try testRing(config, fd);
    defer ring.deinit();

    ring.prime();

    const local = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    const server = try std.Io.net.IpAddress.parse("127.0.0.1", TEST_PORT);
    const sender = try local.bind(std.testing.io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
    defer sender.close(std.testing.io);

    for (0..3) |_| {
        for (0..RECV_SLOTS) |_| try sender.send(std.testing.io, &server, "x");
        try std.testing.expect(ring.pass(test_support.noopHandler));
    }

    // A slot that was not armed again would leave this last sender unheard.
    const last = try local.bind(std.testing.io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
    defer last.close(std.testing.io);

    try last.send(std.testing.io, &server, "x");
    for (0..8) |_| try std.testing.expect(ring.pass(test_support.noopHandler));

    try std.testing.expectEqual(@as(usize, 2), ring.worker.peers.live);
}

test "zix webrtc dispatch: Ring, a datagram past max_recv_buf opens no peer" {
    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, TEST_PORT);
    config.max_recv_buf = 64;
    const fd = try bind.worker(config);
    defer socket.close(fd);

    var ring = try testRing(config, fd);
    defer ring.deinit();

    ring.prime();

    const local = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    const server = try std.Io.net.IpAddress.parse("127.0.0.1", TEST_PORT);
    const sender = try local.bind(std.testing.io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
    defer sender.close(std.testing.io);

    const large: [65]u8 = @splat(0x16);
    try sender.send(std.testing.io, &server, &large);
    for (0..3) |_| try std.testing.expect(ring.pass(test_support.noopHandler));

    try std.testing.expectEqual(@as(usize, 0), ring.worker.peers.live);
}

