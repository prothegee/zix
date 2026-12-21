//! ZIX Udp datagram RecvBatch
//!
//! ### file: src/zix/udp/datagram/RecvBatch.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Reusable recvmmsg receive batch: one buffer cut into fixed-size slots,
//! wired into the message headers the kernel fills.
//!
//! ### note:
//!
//! recvmmsg is a Linux syscall, recv and recvNow report RecvFailed elsewhere.
//! A datagram larger than slot_size is truncated to the slot.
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
const Datagram = @import("Datagram.zig");
const address = @import("address.zig");

// --------------------------------------------------------- //
// Fields:

/// Owner of every slice below.
allocator: std.mem.Allocator,
/// Payload slots, count * slot_size bytes.
data: []u8,
/// Sender address per slot.
names: []std.posix.sockaddr.in6,
/// One iovec per slot, pointing into data.
iovs: []std.posix.iovec,
/// One message header per slot, what recvmmsg fills.
hdrs: []linux.mmsghdr,
/// Bytes per slot, the largest datagram kept whole.
slot_size: usize,

const Self = @This();

// --------------------------------------------------------- //
// Private:

const IS_LINUX = builtin.target.os.tag == .linux;

/// What the private functions return, translated by innerError.
const Inner = Error || std.mem.Allocator.Error;

/// Map a private error onto the same condition of this module.
fn innerError(err: Inner) Error {
    @branchHint(.cold);

    return switch (err) {
        error.OutOfMemory => Error.ZixUdp_RecvBatch_OutOfMemory,
        error.ZixUdp_RecvBatch_OutOfMemory => Error.ZixUdp_RecvBatch_OutOfMemory,
        error.ZixUdp_RecvBatch_RecvFailed => Error.ZixUdp_RecvBatch_RecvFailed,
    };
}

fn allocate(
    allocator: std.mem.Allocator,
    count: usize,
    slot_size: usize,
) Inner!Self {
    const data = try allocator.alloc(u8, count * slot_size);
    errdefer allocator.free(data);

    const names = try allocator.alloc(std.posix.sockaddr.in6, count);
    errdefer allocator.free(names);

    const iovs = try allocator.alloc(std.posix.iovec, count);
    errdefer allocator.free(iovs);

    const hdrs = try allocator.alloc(linux.mmsghdr, count);

    for (iovs, hdrs, names, 0..) |*iov, *hdr, *name, index| {
        iov.* = .{
            .base = data.ptr + index * slot_size,
            .len = slot_size,
        };
        hdr.* = .{
            .hdr = .{
                .name = @ptrCast(name),
                .namelen = address.SOCKADDR_IN6_LEN,
                .iov = @ptrCast(iov),
                .iovlen = 1,
                .control = null,
                .controllen = 0,
                .flags = 0,
            },
            .len = 0,
        };
    }

    return .{
        .allocator = allocator,
        .data = data,
        .names = names,
        .iovs = iovs,
        .hdrs = hdrs,
        .slot_size = slot_size,
    };
}

/// One recvmmsg call with flags. INTR and AGAIN read as 0 datagrams.
fn receive(self: *Self, fd: std.posix.socket_t, flags: u32) Error!usize {
    if (comptime !IS_LINUX) return Error.ZixUdp_RecvBatch_RecvFailed;

    const rc = linux.recvmmsg(fd, self.hdrs.ptr, @intCast(self.hdrs.len), flags, null);
    switch (linux.errno(rc)) {
        .SUCCESS => return rc,
        .INTR, .AGAIN => return 0,
        else => return Error.ZixUdp_RecvBatch_RecvFailed,
    }
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The slots or headers could not be allocated
    ZixUdp_RecvBatch_OutOfMemory,
    /// recvmmsg failed, or the target has no recvmmsg
    ZixUdp_RecvBatch_RecvFailed,
};

/// Allocate a batch of count slots, slot_size bytes each.
///
/// Param:
/// allocator - std.mem.Allocator (owns the batch until deinit)
/// count - usize (datagrams per recvmmsg call)
/// slot_size - usize (bytes per datagram)
///
/// Return:
/// - Self
/// - Error.ZixUdp_RecvBatch_OutOfMemory when an allocation fails
pub fn init(allocator: std.mem.Allocator, count: usize, slot_size: usize) Error!Self {
    return allocate(allocator, count, slot_size) catch |err| innerError(err);
}

/// Free every slice of the batch.
pub fn deinit(self: *Self) void {
    self.allocator.free(self.data);
    self.allocator.free(self.names);
    self.allocator.free(self.iovs);
    self.allocator.free(self.hdrs);
}

/// Receive up to the slot count in one syscall, waiting for the first.
///
/// Note:
/// - MSG_WAITFORONE returns once one datagram is in, the rest of the batch
///   does not block.
/// - A signal, or a receive timeout set on fd, returns 0 so the caller loops.
///
/// Param:
/// fd - std.posix.socket_t (bound UDP socket)
///
/// Return:
/// - usize (datagrams received, read them with get)
/// - Error.ZixUdp_RecvBatch_RecvFailed when recvmmsg fails
pub fn recv(self: *Self, fd: std.posix.socket_t) Error!usize {
    return self.receive(fd, linux.MSG.WAITFORONE);
}

/// Like recv, but never blocks: 0 when nothing is queued.
///
/// Param:
/// fd - std.posix.socket_t (bound UDP socket)
///
/// Return:
/// - usize (datagrams received, 0 when the queue is empty)
/// - Error.ZixUdp_RecvBatch_RecvFailed when recvmmsg fails
pub fn recvNow(self: *Self, fd: std.posix.socket_t) Error!usize {
    return self.receive(fd, linux.MSG.DONTWAIT);
}

/// The datagram in slot index.
///
/// Param:
/// index - usize (below the count recv or recvNow returned)
///
/// Return:
/// - Datagram (payload view into the slot, and the sender)
pub fn get(self: *const Self, index: usize) Datagram {
    return .{
        .data = self.data[index * self.slot_size ..][0..self.hdrs[index].len],
        .from = self.names[index],
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const socket = @import("socket.zig");

/// Port a raw socket is bound to.
fn testBoundPort(fd: std.posix.socket_t) !u16 {
    var bound: std.posix.sockaddr.in6 = undefined;
    var len: std.posix.socklen_t = address.SOCKADDR_IN6_LEN;
    const rc = linux.getsockname(fd, @ptrCast(&bound), &len);
    if (linux.errno(rc) != .SUCCESS) return error.TestGetsocknameFailed;

    return std.mem.bigToNative(u16, bound.port);
}

/// Send bytes from a fresh std.Io socket to 127.0.0.1:port, return its port.
fn testSend(port: u16, bytes: []const u8) !u16 {
    const local = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    const sender = try local.bind(std.testing.io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
    defer sender.close(std.testing.io);

    const dest = try std.Io.net.IpAddress.parse("127.0.0.1", port);
    try sender.send(std.testing.io, &dest, bytes);

    return sender.address.getPort();
}

test "zix udp datagram: RecvBatch, innerError keeps the condition name" {
    try std.testing.expectEqual(
        Error.ZixUdp_RecvBatch_OutOfMemory,
        innerError(error.OutOfMemory),
    );
    try std.testing.expectEqual(
        Error.ZixUdp_RecvBatch_OutOfMemory,
        innerError(error.ZixUdp_RecvBatch_OutOfMemory),
    );
    try std.testing.expectEqual(
        Error.ZixUdp_RecvBatch_RecvFailed,
        innerError(error.ZixUdp_RecvBatch_RecvFailed),
    );
}

test "zix udp datagram: RecvBatch, init cuts the buffer into slots" {
    var batch = try init(std.testing.allocator, 4, 1500);
    defer batch.deinit();

    try std.testing.expectEqual(@as(usize, 4 * 1500), batch.data.len);
    try std.testing.expectEqual(@as(usize, 4), batch.hdrs.len);
}

test "zix udp datagram: RecvBatch, each iovec points at its own slot" {
    var batch = try init(std.testing.allocator, 3, 100);
    defer batch.deinit();

    for (batch.iovs, 0..) |iov, index| {
        try std.testing.expect(iov.base == batch.data.ptr + index * 100);
        try std.testing.expectEqual(@as(usize, 100), iov.len);
    }
}

test "zix udp datagram: RecvBatch, each header names its own sockaddr" {
    var batch = try init(std.testing.allocator, 3, 100);
    defer batch.deinit();

    for (batch.hdrs, batch.names) |hdr, *name| {
        try std.testing.expect(@intFromPtr(hdr.hdr.name) == @intFromPtr(name));
        try std.testing.expectEqual(address.SOCKADDR_IN6_LEN, hdr.hdr.namelen);
        try std.testing.expectEqual(@as(usize, 1), hdr.hdr.iovlen);
    }
}

test "zix udp datagram: RecvBatch, init with zero slots is empty" {
    var batch = try init(std.testing.allocator, 0, 1500);
    defer batch.deinit();

    try std.testing.expectEqual(@as(usize, 0), batch.hdrs.len);
}

test "zix udp datagram: RecvBatch, init without memory is OutOfMemory" {
    try std.testing.expectError(
        Error.ZixUdp_RecvBatch_OutOfMemory,
        init(std.testing.failing_allocator, 4, 1500),
    );
}

test "zix udp datagram: RecvBatch, init without memory for the headers frees the rest" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{
        .fail_index = 3,
    });

    try std.testing.expectError(
        Error.ZixUdp_RecvBatch_OutOfMemory,
        init(failing.allocator(), 4, 1500),
    );
}

test "zix udp datagram: RecvBatch, recv returns a queued datagram and its sender" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    const fd = try socket.open("127.0.0.1", 0, false);
    defer socket.close(fd);

    var batch = try init(std.testing.allocator, 4, 64);
    defer batch.deinit();

    const sender_port = try testSend(try testBoundPort(fd), "ping");
    const count = try batch.recv(fd);
    const datagram = batch.get(0);

    try std.testing.expect(count >= 1);
    try std.testing.expectEqualStrings("ping", datagram.data);
    try std.testing.expectEqual(sender_port, std.mem.bigToNative(u16, datagram.from.port));
}

test "zix udp datagram: RecvBatch, recvNow on an empty socket is 0" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    const fd = try socket.open("127.0.0.1", 0, false);
    defer socket.close(fd);

    var batch = try init(std.testing.allocator, 4, 64);
    defer batch.deinit();

    try std.testing.expectEqual(@as(usize, 0), try batch.recvNow(fd));
}

test "zix udp datagram: RecvBatch, recv past the receive timeout is 0" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    const fd = try socket.open("127.0.0.1", 0, false);
    defer socket.close(fd);

    const timeout: std.posix.timeval = .{
        .sec = 0,
        .usec = 20_000,
    };
    try std.posix.setsockopt(fd, linux.SOL.SOCKET, linux.SO.RCVTIMEO, std.mem.asBytes(&timeout));

    var batch = try init(std.testing.allocator, 4, 64);
    defer batch.deinit();

    try std.testing.expectEqual(@as(usize, 0), try batch.recv(fd));
}

test "zix udp datagram: RecvBatch, recv on a bad descriptor is RecvFailed" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var batch = try init(std.testing.allocator, 1, 64);
    defer batch.deinit();

    try std.testing.expectError(Error.ZixUdp_RecvBatch_RecvFailed, batch.recv(-1));
}

test "zix udp datagram: RecvBatch, a datagram past slot_size is truncated to the slot" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    const fd = try socket.open("127.0.0.1", 0, false);
    defer socket.close(fd);

    var batch = try init(std.testing.allocator, 1, 4);
    defer batch.deinit();

    _ = try testSend(try testBoundPort(fd), "toolong");
    _ = try batch.recv(fd);

    try std.testing.expectEqualStrings("tool", batch.get(0).data);
}

