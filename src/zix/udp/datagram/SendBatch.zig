//! ZIX Udp datagram SendBatch
//!
//! ### file: src/zix/udp/datagram/SendBatch.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Reusable send batch: replies are copied into one buffer and leave together
//! as one sendmmsg, as GSO groups, as io_uring sendmsg SQEs, or one by one
//! through std.Io.
//!
//! ### note:
//!
//! The copy keeps a reply valid even when the handler hands back bytes that
//! live in the receive buffer. ring_sent counts the replies already put on a
//! ring, flush sends only the rest, so a reply never leaves twice.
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
const PortableSink = @import("PortableSink.zig");
const address = @import("address.zig");
const gso_mod = @import("gso.zig");

// --------------------------------------------------------- //
// Fields:

/// Owner of every slice below.
allocator: std.mem.Allocator,
/// Reply bytes, back to back in queue order.
data: []u8,
/// Destination per reply.
names: []std.posix.sockaddr.in6,
/// One iovec per reply, pointing into data.
iovs: []std.posix.iovec,
/// One message header per reply, what sendmmsg reads.
hdrs: []linux.mmsghdr,
/// Max replies per batch.
cap: usize,
/// Bytes of data in use.
used: usize = 0,
/// Replies queued.
count: usize = 0,
/// Coalesce same-peer replies with UDP GSO on flush. Set only after
/// the gso.zig probe confirms the kernel supports it.
gso: bool = false,
/// Replies submitUring already put on a ring. flush skips them.
ring_sent: usize = 0,
/// Per GSO group iovec for submitUring, indexed by the group's first reply.
gso_iovs: []std.posix.iovec_const,
/// Per GSO group message header for submitUring.
gso_msgs: []linux.msghdr_const,
/// Per GSO group control message for submitUring.
gso_controls: []gso_mod.Control,
/// Where flush sends when there is no raw descriptor (every target but
/// Linux). Null on Linux, where flush sends on the descriptor it gets.
portable: ?PortableSink = null,

const Self = @This();

// --------------------------------------------------------- //
// Private:

const IS_LINUX = builtin.target.os.tag == .linux;

/// What the private functions return, translated by innerError.
const Inner = Error || std.mem.Allocator.Error || gso_mod.Error;

/// Map a private error onto the same condition of this module.
fn innerError(err: Inner) Error {
    @branchHint(.cold);

    return switch (err) {
        error.OutOfMemory => Error.ZixUdp_SendBatch_OutOfMemory,
        error.ZixUdp_Gso_SendFailed => Error.ZixUdp_SendBatch_SendFailed,
        error.ZixUdp_SendBatch_OutOfMemory => Error.ZixUdp_SendBatch_OutOfMemory,
        error.ZixUdp_SendBatch_SendFailed => Error.ZixUdp_SendBatch_SendFailed,
    };
}

fn allocate(
    allocator: std.mem.Allocator,
    count: usize,
    buf_bytes: usize,
) Inner!Self {
    const data = try allocator.alloc(u8, buf_bytes);
    errdefer allocator.free(data);

    const names = try allocator.alloc(std.posix.sockaddr.in6, count);
    errdefer allocator.free(names);

    const iovs = try allocator.alloc(std.posix.iovec, count);
    errdefer allocator.free(iovs);

    const hdrs = try allocator.alloc(linux.mmsghdr, count);
    errdefer allocator.free(hdrs);

    const gso_iovs = try allocator.alloc(std.posix.iovec_const, count);
    errdefer allocator.free(gso_iovs);

    const gso_msgs = try allocator.alloc(linux.msghdr_const, count);
    errdefer allocator.free(gso_msgs);

    const gso_controls = try allocator.alloc(gso_mod.Control, count);

    return .{
        .allocator = allocator,
        .data = data,
        .names = names,
        .iovs = iovs,
        .hdrs = hdrs,
        .cap = count,
        .gso_iovs = gso_iovs,
        .gso_msgs = gso_msgs,
        .gso_controls = gso_controls,
    };
}

/// Total bytes of the GSO group of len replies starting at index.
fn groupBytes(self: *const Self, index: usize, len: usize) usize {
    var total: usize = 0;
    for (self.iovs[index..][0..len]) |iov| total += iov.len;

    return total;
}

/// Segment size of a group: 0 for a group of one, no split needed.
fn groupSegment(self: *const Self, index: usize, len: usize) u16 {
    if (len < 2) return 0;

    return @intCast(self.iovs[index].len);
}

/// Send the queued replies past ring_sent, one sendmsg per GSO group.
fn flushGso(self: *Self, fd: std.posix.socket_t) Inner!void {
    var index = self.ring_sent;
    while (index < self.count) {
        const len = gso_mod.groupLen(self.iovs[0..self.count], self.names[0..self.count], index);
        const bytes = self.iovs[index].base[0..self.groupBytes(index, len)];
        const seg_size = self.groupSegment(index, len);

        try gso_mod.sendSegments(fd, bytes, seg_size, &self.names[index]);

        index += len;
    }
}

/// Send the queued replies past ring_sent with sendmmsg.
fn flushBatch(self: *Self, fd: std.posix.socket_t) Error!void {
    var sent = self.ring_sent;
    while (sent < self.count) {
        const rc = linux.sendmmsg(fd, self.hdrs.ptr + sent, @intCast(self.count - sent), 0);
        switch (linux.errno(rc)) {
            .SUCCESS => {},
            .INTR => continue,
            else => return Error.ZixUdp_SendBatch_SendFailed,
        }
        if (rc == 0) break;

        sent += rc;
    }
}

/// A free SQE, submitting the backlog and retrying once when the SQ is full.
fn getSqe(ring: *linux.IoUring) ?*linux.io_uring_sqe {
    return ring.get_sqe() catch |err| switch (err) {
        error.SubmissionQueueFull => {
            _ = ring.submit() catch |submit_err| switch (submit_err) {
                else => return null,
            };

            return ring.get_sqe() catch |retry_err| switch (retry_err) {
                error.SubmissionQueueFull => null,
            };
        },
    };
}

/// submitUring with gso set: one persistent message per GSO group, so the
/// SQE pointers stay valid until the completion.
fn submitUringGso(self: *Self, ring: *linux.IoUring, fd: std.posix.socket_t, tag: u64) usize {
    var submitted: usize = 0;
    var index = self.ring_sent;
    while (index < self.count) {
        const len = gso_mod.groupLen(self.iovs[0..self.count], self.names[0..self.count], index);
        const seg_size = self.groupSegment(index, len);

        self.gso_iovs[index] = .{
            .base = self.iovs[index].base,
            .len = self.groupBytes(index, len),
        };
        self.gso_msgs[index] = .{
            .name = @ptrCast(&self.names[index]),
            .namelen = address.SOCKADDR_IN6_LEN,
            .iov = self.gso_iovs[index..][0..1].ptr,
            .iovlen = 1,
            .control = null,
            .controllen = 0,
            .flags = 0,
        };
        if (seg_size > 0) {
            self.gso_controls[index] = gso_mod.control(seg_size);
            self.gso_msgs[index].control = &self.gso_controls[index];
            self.gso_msgs[index].controllen = gso_mod.CMSG_LEN;
        }

        const sqe = getSqe(ring) orelse break;
        sqe.prep_sendmsg(fd, &self.gso_msgs[index], 0);
        sqe.user_data = tag;
        submitted += 1;

        index += len;
    }
    self.ring_sent = index;

    return submitted;
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The buffer or headers could not be allocated
    ZixUdp_SendBatch_OutOfMemory,
    /// sendmmsg or sendmsg failed, or no send path exists on this target
    ZixUdp_SendBatch_SendFailed,
};

/// Allocate a batch of up to count replies, buf_bytes payload bytes in total.
///
/// Param:
/// allocator - std.mem.Allocator (owns the batch until deinit)
/// count - usize (max replies per flush)
/// buf_bytes - usize (max payload bytes per flush)
///
/// Return:
/// - Self
/// - Error.ZixUdp_SendBatch_OutOfMemory when an allocation fails
pub fn init(allocator: std.mem.Allocator, count: usize, buf_bytes: usize) Error!Self {
    return allocate(allocator, count, buf_bytes) catch |err| innerError(err);
}

/// Free every slice of the batch.
pub fn deinit(self: *Self) void {
    self.allocator.free(self.data);
    self.allocator.free(self.names);
    self.allocator.free(self.iovs);
    self.allocator.free(self.hdrs);
    self.allocator.free(self.gso_iovs);
    self.allocator.free(self.gso_msgs);
    self.allocator.free(self.gso_controls);
}

/// Copy one reply to dest into the batch.
///
/// Param:
/// dest - std.posix.sockaddr.in6 (destination)
/// bytes - []const u8 (reply payload)
///
/// Return:
/// - true when queued
/// - false when the batch is full by count or bytes, flush and retry
pub fn queue(self: *Self, dest: std.posix.sockaddr.in6, bytes: []const u8) bool {
    const room = self.reserve(bytes.len) orelse return false;

    @memcpy(room[0..bytes.len], bytes);
    self.commit(dest, bytes.len);

    return true;
}

/// The free tail of the batch, for a reply written in place (no copy).
///
/// Param:
/// needed - usize (bytes the reply may take)
///
/// Return:
/// - []u8 (at least needed bytes, pair it with commit)
/// - null when the batch is full by count or bytes, flush and retry
pub fn reserve(self: *Self, needed: usize) ?[]u8 {
    if (self.count >= self.cap) return null;
    if (self.used + needed > self.data.len) return null;

    return self.data[self.used..];
}

/// Record a reply of len bytes now at the batch tail, to dest.
///
/// Note:
/// - len must fit the room a preceding reserve confirmed.
///
/// Param:
/// dest - std.posix.sockaddr.in6 (destination)
/// len - usize (bytes written at the tail)
///
/// Return:
/// - void
pub fn commit(self: *Self, dest: std.posix.sockaddr.in6, len: usize) void {
    const slot = self.count;

    self.names[slot] = dest;
    self.iovs[slot] = .{
        .base = self.data.ptr + self.used,
        .len = len,
    };
    self.hdrs[slot] = .{
        .hdr = .{
            .name = @ptrCast(&self.names[slot]),
            .namelen = address.SOCKADDR_IN6_LEN,
            .iov = @ptrCast(&self.iovs[slot]),
            .iovlen = 1,
            .control = null,
            .controllen = 0,
            .flags = 0,
        },
        .len = 0,
    };

    self.used += len;
    self.count += 1;
}

/// Send every queued reply past ring_sent, then reset the batch.
///
/// Note:
/// - With portable set, the replies go through std.Io and fd is ignored.
/// - With gso set, same-peer runs leave as GSO groups.
/// - On a failure the batch is kept, the caller resets it.
///
/// Param:
/// fd - std.posix.socket_t (bound UDP socket)
///
/// Return:
/// - void
/// - Error.ZixUdp_SendBatch_SendFailed when a send fails, or there is no
///   send path on this target
pub fn flush(self: *Self, fd: std.posix.socket_t) Error!void {
    if (self.portable) |sink| {
        self.flushPortable(sink.socket, sink.io);

        return;
    }

    // sendmmsg is a raw Linux syscall, elsewhere its number means something
    // else. A caller off Linux sets portable instead.
    if (comptime !IS_LINUX) return Error.ZixUdp_SendBatch_SendFailed;

    if (self.gso) {
        self.flushGso(fd) catch |err| return innerError(err);
    } else {
        try self.flushBatch(fd);
    }

    self.reset();
}

/// Put every reply queued since the last submit on ring as sendmsg SQEs.
///
/// Note:
/// - Neither waits nor resets: the caller reaps one completion per SQE
///   before it resets or reuses the batch.
/// - A ring too full for every SQE returns the count submitted, the rest go
///   on the next call.
///
/// Param:
/// ring - *linux.IoUring (the worker ring)
/// fd - std.posix.socket_t (UDP socket the SQEs send on)
/// tag - u64 (user_data of every SQE)
///
/// Return:
/// - usize (SQEs submitted by this call)
pub fn submitUring(self: *Self, ring: *linux.IoUring, fd: std.posix.socket_t, tag: u64) usize {
    if (self.gso) return self.submitUringGso(ring, fd, tag);

    var submitted: usize = 0;
    for (self.hdrs[self.ring_sent..self.count]) |*hdr| {
        const sqe = getSqe(ring) orelse break;
        sqe.prep_sendmsg(fd, @ptrCast(&hdr.hdr), 0);
        sqe.user_data = tag;
        submitted += 1;
    }
    self.ring_sent += submitted;

    return submitted;
}

/// Drop every queued reply without sending.
pub fn reset(self: *Self) void {
    self.used = 0;
    self.count = 0;
    self.ring_sent = 0;
}

/// Send every queued reply one by one through std.Io, then reset.
///
/// Note:
/// - A failed send is dropped, not retried: UDP gives no delivery guarantee,
///   and one unreachable peer must not stall the replies behind it.
///
/// Param:
/// socket - std.Io.net.Socket (bound datagram socket)
/// io - std.Io (the io the socket belongs to)
///
/// Return:
/// - void, the batch is reset either way
pub fn flushPortable(self: *Self, socket: std.Io.net.Socket, io: std.Io) void {
    defer self.reset();

    for (self.names[0..self.count], self.iovs[0..self.count]) |name, iov| {
        const dest = address.sockaddr6ToIp(name);

        socket.send(io, &dest, iov.base[0..iov.len]) catch |err| switch (err) {
            // Dropped on purpose, see the note.
            else => continue,
        };
    }
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const RecvBatch = @import("RecvBatch.zig");
const socket_mod = @import("socket.zig");
const socket_poll = @import("../../utils/socket/poll.zig");

/// A descriptor that was never opened.
const NEVER_OPENED: std.posix.socket_t = if (builtin.target.os.tag == .windows)
    std.os.windows.INVALID_HANDLE_VALUE
else
    -1;

/// Bind a loopback std.Io UDP socket on a free port.
fn testBind() !std.Io.net.Socket {
    const local = try std.Io.net.IpAddress.parse("127.0.0.1", 0);

    return local.bind(std.testing.io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
}

/// Receive one datagram on socket, waiting up to one second.
fn testReceive(socket: std.Io.net.Socket, out: []u8) ![]u8 {
    if (!try socket_poll.waitReady(socket.handle, socket_poll.READABLE, 1000)) {
        return error.TestNoDatagram;
    }

    const message = try socket.receive(std.testing.io, out);

    return message.data;
}

fn testDest(socket: std.Io.net.Socket) std.posix.sockaddr.in6 {
    return address.ipToSockaddr6(socket.address);
}

test "zix udp datagram: SendBatch, innerError keeps the condition name" {
    try std.testing.expectEqual(
        Error.ZixUdp_SendBatch_OutOfMemory,
        innerError(error.OutOfMemory),
    );
    try std.testing.expectEqual(
        Error.ZixUdp_SendBatch_SendFailed,
        innerError(error.ZixUdp_Gso_SendFailed),
    );
    try std.testing.expectEqual(
        Error.ZixUdp_SendBatch_OutOfMemory,
        innerError(error.ZixUdp_SendBatch_OutOfMemory),
    );
    try std.testing.expectEqual(
        Error.ZixUdp_SendBatch_SendFailed,
        innerError(error.ZixUdp_SendBatch_SendFailed),
    );
}

test "zix udp datagram: SendBatch, queue copies replies in order" {
    var batch = try init(std.testing.allocator, 2, 32);
    defer batch.deinit();

    const dest = try address.parseBind("127.0.0.1", 1234);
    try std.testing.expect(batch.queue(dest, "ab"));
    try std.testing.expect(batch.queue(dest, "cde"));

    try std.testing.expectEqualStrings("abcde", batch.data[0..batch.used]);
    try std.testing.expectEqual(@as(usize, 2), batch.iovs[0].len);
    try std.testing.expectEqual(@as(usize, 3), batch.iovs[1].len);
}

test "zix udp datagram: SendBatch, queue past the count cap is refused" {
    var batch = try init(std.testing.allocator, 2, 32);
    defer batch.deinit();

    const dest = try address.parseBind("127.0.0.1", 1234);
    _ = batch.queue(dest, "a");
    _ = batch.queue(dest, "b");

    try std.testing.expect(!batch.queue(dest, "c"));
    try std.testing.expectEqual(@as(usize, 2), batch.count);
}

test "zix udp datagram: SendBatch, queue past the byte cap is refused" {
    var batch = try init(std.testing.allocator, 4, 4);
    defer batch.deinit();

    const dest = try address.parseBind("127.0.0.1", 1234);

    try std.testing.expect(batch.queue(dest, "abcd"));
    try std.testing.expect(!batch.queue(dest, "x"));
}

test "zix udp datagram: SendBatch, commit wires the header to its slot" {
    var batch = try init(std.testing.allocator, 2, 32);
    defer batch.deinit();

    const dest = try address.parseBind("127.0.0.1", 1234);
    _ = batch.queue(dest, "ab");

    const hdr = batch.hdrs[0].hdr;
    try std.testing.expect(@intFromPtr(hdr.name) == @intFromPtr(&batch.names[0]));
    try std.testing.expect(@intFromPtr(hdr.iov) == @intFromPtr(&batch.iovs[0]));
    try std.testing.expectEqual(dest.port, batch.names[0].port);
}

test "zix udp datagram: SendBatch, reserve and commit write in place like queue" {
    var batch = try init(std.testing.allocator, 2, 32);
    defer batch.deinit();

    const dest = try address.parseBind("127.0.0.1", 1234);

    const first = batch.reserve(8) orelse return error.TestUnexpectedResult;
    @memcpy(first[0..2], "ab");
    batch.commit(dest, 2);

    const second = batch.reserve(8) orelse return error.TestUnexpectedResult;
    @memcpy(second[0..3], "cde");
    batch.commit(dest, 3);

    try std.testing.expectEqualStrings("abcde", batch.data[0..batch.used]);
}

test "zix udp datagram: SendBatch, reserve past the count cap is null" {
    var batch = try init(std.testing.allocator, 1, 32);
    defer batch.deinit();

    _ = batch.queue(try address.parseBind("127.0.0.1", 1234), "a");

    try std.testing.expect(batch.reserve(1) == null);
}

test "zix udp datagram: SendBatch, reserve of exactly the buffer fits" {
    var batch = try init(std.testing.allocator, 2, 32);
    defer batch.deinit();

    try std.testing.expect(batch.reserve(32) != null);
    try std.testing.expect(batch.reserve(33) == null);
}

test "zix udp datagram: SendBatch, reset empties the batch" {
    var batch = try init(std.testing.allocator, 2, 32);
    defer batch.deinit();

    _ = batch.queue(try address.parseBind("127.0.0.1", 1234), "ab");
    batch.ring_sent = 1;
    batch.reset();

    try std.testing.expectEqual(@as(usize, 0), batch.count);
    try std.testing.expectEqual(@as(usize, 0), batch.used);
    try std.testing.expectEqual(@as(usize, 0), batch.ring_sent);
}

test "zix udp datagram: SendBatch, init without memory is OutOfMemory" {
    try std.testing.expectError(
        Error.ZixUdp_SendBatch_OutOfMemory,
        init(std.testing.failing_allocator, 4, 64),
    );
}

test "zix udp datagram: SendBatch, init without memory for the last slice frees the rest" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{
        .fail_index = 6,
    });

    try std.testing.expectError(
        Error.ZixUdp_SendBatch_OutOfMemory,
        init(failing.allocator(), 4, 64),
    );
}

test "zix udp datagram: SendBatch, groupSegment of a single reply is 0" {
    var batch = try init(std.testing.allocator, 2, 64);
    defer batch.deinit();

    _ = batch.queue(try address.parseBind("127.0.0.1", 1234), "abcd");

    try std.testing.expectEqual(@as(u16, 0), batch.groupSegment(0, 1));
    try std.testing.expectEqual(@as(usize, 4), batch.groupBytes(0, 1));
}

test "zix udp datagram: SendBatch, flushPortable delivers every reply and resets" {
    const receiver = try testBind();
    defer receiver.close(std.testing.io);

    const sender = try testBind();
    defer sender.close(std.testing.io);

    var batch = try init(std.testing.allocator, 4, 64);
    defer batch.deinit();

    _ = batch.queue(testDest(receiver), "first");
    _ = batch.queue(testDest(receiver), "second");
    batch.flushPortable(sender, std.testing.io);

    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("first", try testReceive(receiver, &buf));
    try std.testing.expectEqualStrings("second", try testReceive(receiver, &buf));
    try std.testing.expectEqual(@as(usize, 0), batch.count);
}

test "zix udp datagram: SendBatch, flushPortable of an empty batch stays empty" {
    const sender = try testBind();
    defer sender.close(std.testing.io);

    var batch = try init(std.testing.allocator, 4, 64);
    defer batch.deinit();

    batch.flushPortable(sender, std.testing.io);

    try std.testing.expectEqual(@as(usize, 0), batch.count);
}

test "zix udp datagram: SendBatch, flush with a portable sink ignores the descriptor" {
    const receiver = try testBind();
    defer receiver.close(std.testing.io);

    const sender = try testBind();
    defer sender.close(std.testing.io);

    var batch = try init(std.testing.allocator, 4, 64);
    defer batch.deinit();
    batch.portable = .{
        .socket = sender,
        .io = std.testing.io,
    };

    _ = batch.queue(testDest(receiver), "first");
    try batch.flush(NEVER_OPENED);

    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("first", try testReceive(receiver, &buf));
    try std.testing.expectEqual(@as(usize, 0), batch.count);
}

test "zix udp datagram: SendBatch, flush sends every reply with sendmmsg" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    const receiver = try testBind();
    defer receiver.close(std.testing.io);

    const fd = try socket_mod.open("127.0.0.1", 0, false);
    defer socket_mod.close(fd);

    var batch = try init(std.testing.allocator, 4, 64);
    defer batch.deinit();

    _ = batch.queue(testDest(receiver), "first");
    _ = batch.queue(testDest(receiver), "second");
    try batch.flush(fd);

    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("first", try testReceive(receiver, &buf));
    try std.testing.expectEqualStrings("second", try testReceive(receiver, &buf));
    try std.testing.expectEqual(@as(usize, 0), batch.count);
}

test "zix udp datagram: SendBatch, flush skips the ring_sent prefix" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    const receiver = try testBind();
    defer receiver.close(std.testing.io);

    const fd = try socket_mod.open("127.0.0.1", 0, false);
    defer socket_mod.close(fd);

    var batch = try init(std.testing.allocator, 4, 64);
    defer batch.deinit();

    _ = batch.queue(testDest(receiver), "first");
    _ = batch.queue(testDest(receiver), "second");
    batch.ring_sent = 1;
    try batch.flush(fd);

    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("second", try testReceive(receiver, &buf));
    try std.testing.expectEqual(@as(usize, 0), batch.ring_sent);
}

test "zix udp datagram: SendBatch, flush on a bad descriptor is SendFailed" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var batch = try init(std.testing.allocator, 4, 64);
    defer batch.deinit();

    _ = batch.queue(try address.parseBind("127.0.0.1", 9), "x");

    try std.testing.expectError(Error.ZixUdp_SendBatch_SendFailed, batch.flush(NEVER_OPENED));
    try std.testing.expectEqual(@as(usize, 1), batch.count);
}

test "zix udp datagram: SendBatch, flush with gso delivers a same-peer group" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    const receiver = try testBind();
    defer receiver.close(std.testing.io);

    const fd = try socket_mod.open("127.0.0.1", 0, false);
    defer socket_mod.close(fd);

    if (!gso_mod.probe(fd)) return error.SkipZigTest;

    var batch = try init(std.testing.allocator, 4, 64);
    defer batch.deinit();
    batch.gso = true;

    _ = batch.queue(testDest(receiver), "aaaa");
    _ = batch.queue(testDest(receiver), "bb");
    try batch.flush(fd);

    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("aaaa", try testReceive(receiver, &buf));
    try std.testing.expectEqualStrings("bb", try testReceive(receiver, &buf));
}

test "zix udp datagram: SendBatch, flush with gso on a bad descriptor is SendFailed" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var batch = try init(std.testing.allocator, 4, 64);
    defer batch.deinit();
    batch.gso = true;

    _ = batch.queue(try address.parseBind("127.0.0.1", 9), "x");

    try std.testing.expectError(Error.ZixUdp_SendBatch_SendFailed, batch.flush(NEVER_OPENED));
}

test "zix udp datagram: SendBatch, submitUring puts a reply on the ring" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var ring = linux.IoUring.init(8, 0) catch |err| switch (err) {
        // No io_uring here (old kernel, seccomp, RLIMIT_MEMLOCK).
        else => return error.SkipZigTest,
    };
    defer ring.deinit();

    const receiver = try testBind();
    defer receiver.close(std.testing.io);

    const fd = try socket_mod.open("127.0.0.1", 0, false);
    defer socket_mod.close(fd);

    var batch = try init(std.testing.allocator, 4, 64);
    defer batch.deinit();

    _ = batch.queue(testDest(receiver), "hello");

    try std.testing.expectEqual(@as(usize, 1), batch.submitUring(&ring, fd, 42));
    try std.testing.expectEqual(@as(usize, 1), batch.ring_sent);

    _ = try ring.submit_and_wait(1);
    var cqes: [4]linux.io_uring_cqe = undefined;
    const reaped = try ring.copy_cqes(&cqes, 0);

    var buf: [64]u8 = undefined;
    try std.testing.expect(reaped >= 1);
    try std.testing.expectEqual(@as(u64, 42), cqes[0].user_data);
    try std.testing.expectEqualStrings("hello", try testReceive(receiver, &buf));
}

test "zix udp datagram: SendBatch, submitUring with gso puts one SQE per group" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var ring = linux.IoUring.init(8, 0) catch |err| switch (err) {
        // No io_uring here (old kernel, seccomp, RLIMIT_MEMLOCK).
        else => return error.SkipZigTest,
    };
    defer ring.deinit();

    const receiver = try testBind();
    defer receiver.close(std.testing.io);

    const fd = try socket_mod.open("127.0.0.1", 0, false);
    defer socket_mod.close(fd);

    if (!gso_mod.probe(fd)) return error.SkipZigTest;

    var batch = try init(std.testing.allocator, 4, 64);
    defer batch.deinit();
    batch.gso = true;

    _ = batch.queue(testDest(receiver), "aaaa");
    _ = batch.queue(testDest(receiver), "bb");

    try std.testing.expectEqual(@as(usize, 1), batch.submitUring(&ring, fd, 7));
    try std.testing.expectEqual(@as(usize, 2), batch.ring_sent);

    _ = try ring.submit_and_wait(1);
    var cqes: [4]linux.io_uring_cqe = undefined;
    _ = try ring.copy_cqes(&cqes, 0);

    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("aaaa", try testReceive(receiver, &buf));
    try std.testing.expectEqualStrings("bb", try testReceive(receiver, &buf));
}

test "zix udp datagram: SendBatch, flush after a full submitUring sends nothing again" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var ring = linux.IoUring.init(8, 0) catch |err| switch (err) {
        // No io_uring here (old kernel, seccomp, RLIMIT_MEMLOCK).
        else => return error.SkipZigTest,
    };
    defer ring.deinit();

    const receiver = try testBind();
    defer receiver.close(std.testing.io);

    const fd = try socket_mod.open("127.0.0.1", 0, false);
    defer socket_mod.close(fd);

    var batch = try init(std.testing.allocator, 4, 64);
    defer batch.deinit();

    _ = batch.queue(testDest(receiver), "once");
    _ = batch.submitUring(&ring, fd, 1);
    _ = try ring.submit_and_wait(1);
    try batch.flush(fd);

    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("once", try testReceive(receiver, &buf));
    const again = try socket_poll.waitReady(receiver.handle, socket_poll.READABLE, 50);

    try std.testing.expect(!again);
}

