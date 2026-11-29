//! ZIX Http3 dispatch UringTx
//!
//! ### file: src/zix/udp/http3/dispatch/UringTx.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The double-buffered send batch of one io_uring worker: one buffer fills
//! while the other's sendmsg SQEs are still in flight.
//!
//! ### note:
//!
//! n/a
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
const IoUring = std.os.linux.IoUring;
const SendBatch = @import("../../datagram/SendBatch.zig");

// --------------------------------------------------------- //
// Fields:

/// The two send batches.
bufs: [2]SendBatch,
/// Send SQEs in flight per buffer.
inflight: [2]usize = @splat(0),
/// Index of the buffer being filled.
cur: usize = 0,

const Self = @This();

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// A send batch could not be allocated
    ZixHttp3_UringTx_OutOfMemory,
};

/// The user_data of each buffer's send SQEs. Above every recv slot index and
/// below the multishot tag.
pub const TAGS = [2]u64{ 1 << 32, (1 << 32) + 1 };

/// Allocate both send batches.
///
/// Param:
/// allocator - std.mem.Allocator (owns both until deinit)
/// count - usize (datagrams per batch)
/// buf_bytes - usize (bytes per batch)
///
/// Return:
/// - Self
/// - Error.ZixHttp3_UringTx_OutOfMemory
pub fn init(allocator: std.mem.Allocator, count: usize, buf_bytes: usize) Error!Self {
    var first = SendBatch.init(allocator, count, buf_bytes) catch |err| switch (err) {
        error.ZixUdp_SendBatch_OutOfMemory,
        error.ZixUdp_SendBatch_SendFailed,
        => return Error.ZixHttp3_UringTx_OutOfMemory,
    };
    errdefer first.deinit();

    const second = SendBatch.init(allocator, count, buf_bytes) catch |err| switch (err) {
        error.ZixUdp_SendBatch_OutOfMemory,
        error.ZixUdp_SendBatch_SendFailed,
        => return Error.ZixHttp3_UringTx_OutOfMemory,
    };

    return .{
        .bufs = .{
            first,
            second,
        },
    };
}

/// Free both send batches. Close the ring first, its SQEs point into them.
///
/// Return:
/// - void
pub fn deinit(self: *Self) void {
    self.bufs[0].deinit();
    self.bufs[1].deinit();
}

/// Turn GSO on or off for both buffers.
///
/// Param:
/// enabled - bool (whether same-peer runs leave as GSO groups)
///
/// Return:
/// - void
pub fn setGso(self: *Self, enabled: bool) void {
    self.bufs[0].gso = enabled;
    self.bufs[1].gso = enabled;
}

/// The buffer being filled.
///
/// Return:
/// - *SendBatch
pub fn active(self: *Self) *SendBatch {
    return &self.bufs[self.cur];
}

/// Account one send completion.
///
/// Param:
/// user_data - u64 (the completion tag)
///
/// Return:
/// - bool (true when the completion was one of ours)
pub fn reap(self: *Self, user_data: u64) bool {
    for (TAGS, 0..) |tag, index| {
        if (user_data != tag) continue;

        self.inflight[index] -|= 1;

        return true;
    }

    return false;
}

/// Whether the active buffer still has queued datagrams not yet submitted.
///
/// Return:
/// - bool
pub fn activeTailPending(self: *const Self) bool {
    return self.bufs[self.cur].ring_sent < self.bufs[self.cur].count;
}

/// Submit the active buffer's new datagrams, then swap to the other buffer
/// once the active one is fully submitted and the other has nothing in flight.
///
/// Note:
/// - A buffer is never reset while one of its sends is in flight, so the
///   kernel never reads a reused slot.
///
/// Param:
/// ring - *IoUring (the worker ring)
/// fd - std.posix.socket_t (the bound UDP socket)
///
/// Return:
/// - usize (SQEs submitted)
pub fn submitAndSwap(self: *Self, ring: *IoUring, fd: std.posix.socket_t) usize {
    const submitted = self.bufs[self.cur].submitUring(ring, fd, TAGS[self.cur]);
    self.inflight[self.cur] += submitted;
    if (self.activeTailPending()) return submitted;

    const other = 1 - self.cur;
    if (self.inflight[other] == 0) {
        self.bufs[other].reset();
        self.cur = other;
    }

    return submitted;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const address = @import("../../datagram/address.zig");
const socket = @import("../../datagram/socket.zig");

fn testRing() ?IoUring {
    return IoUring.init(16, 0) catch |err| switch (err) {
        // No io_uring here (sandbox or old kernel): the caller skips.
        else => null,
    };
}

fn testDest(port: u16) !std.posix.sockaddr.in6 {
    return address.ipToSockaddr6(try std.Io.net.IpAddress.parse("127.0.0.1", port));
}

test "zix http3 dispatch: UringTx, activeTailPending gates on a fully submitted buffer" {
    var tx = try Self.init(std.testing.allocator, 4, 256);
    defer tx.deinit();

    try std.testing.expect(!tx.activeTailPending());
    try std.testing.expect(tx.active().queue(try testDest(19080), "tail"));
    try std.testing.expect(tx.activeTailPending());

    tx.bufs[tx.cur].ring_sent = tx.bufs[tx.cur].count;
    try std.testing.expect(!tx.activeTailPending());
}

test "zix http3 dispatch: UringTx, reap matches only its own two tags" {
    var tx = try Self.init(std.testing.allocator, 4, 256);
    defer tx.deinit();

    try std.testing.expect(!tx.reap(999));

    tx.inflight[1] = 2;
    try std.testing.expect(tx.reap(TAGS[1]));
    try std.testing.expectEqual(@as(usize, 1), tx.inflight[1]);

    try std.testing.expect(tx.reap(TAGS[0]));
    try std.testing.expectEqual(@as(usize, 0), tx.inflight[0]);
}

test "zix http3 dispatch: UringTx, setGso reaches both buffers" {
    var tx = try Self.init(std.testing.allocator, 4, 256);
    defer tx.deinit();

    tx.setGso(true);

    try std.testing.expect(tx.bufs[0].gso);
    try std.testing.expect(tx.bufs[1].gso);
}

test "zix http3 dispatch: UringTx, submitAndSwap waits for the other buffer to drain" {
    var ring = testRing() orelse return error.SkipZigTest;
    defer ring.deinit();

    const fd = try socket.open("127.0.0.1", 0, false);
    defer socket.close(fd);

    var tx = try Self.init(std.testing.allocator, 4, 256);
    defer tx.deinit();

    try std.testing.expect(tx.active().queue(try testDest(19079), "one"));
    _ = tx.submitAndSwap(&ring, fd);
    try std.testing.expectEqual(@as(usize, 1), tx.cur);
    try std.testing.expectEqual(@as(usize, 1), tx.inflight[0]);

    _ = tx.submitAndSwap(&ring, fd);
    try std.testing.expectEqual(@as(usize, 1), tx.cur);

    _ = try ring.submit_and_wait(1);
    var cqes: [4]linux.io_uring_cqe = undefined;
    const reaped = try ring.copy_cqes(&cqes, 0);
    for (cqes[0..reaped]) |cqe| _ = tx.reap(cqe.user_data);
    try std.testing.expectEqual(@as(usize, 0), tx.inflight[0]);

    _ = tx.submitAndSwap(&ring, fd);
    try std.testing.expectEqual(@as(usize, 0), tx.cur);
}

