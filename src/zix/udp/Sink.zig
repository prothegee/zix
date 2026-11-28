//! ZIX Udp Sink
//!
//! ### file: src/zix/udp/Sink.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Reply queue handed to a raw UDP handler: replies are copied into the send
//! batch and leave together after the handler returns.
//!
//! ### note:
//!
//! The copy makes handler-local reply bytes safe. A reply into a full batch
//! flushes the batch first. A reply that still does not fit, or a failed
//! flush, drops the reply (UDP gives no delivery guarantee).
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
const SendBatch = @import("datagram/SendBatch.zig");
const address = @import("datagram/address.zig");

// --------------------------------------------------------- //
// Fields:

/// Send batch of the worker serving this datagram.
batch: *SendBatch,
/// Socket a mid-handler flush sends on.
fd: std.posix.socket_t,
/// Sender of the datagram being handled, as the kernel reported it.
sender: std.posix.sockaddr.in6,

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// Queue bytes to dest, flushing once when the batch is full.
fn enqueue(self: *Self, dest: std.posix.sockaddr.in6, bytes: []const u8) void {
    if (self.batch.queue(dest, bytes)) return;

    self.batch.flush(self.fd) catch |err| switch (err) {
        // The reply is dropped. The worker resets the batch on its own flush.
        error.ZixUdp_SendBatch_SendFailed,
        error.ZixUdp_SendBatch_OutOfMemory,
        => return,
    };

    // Still too large for an empty batch: dropped, see the file note.
    _ = self.batch.queue(dest, bytes);
}

// --------------------------------------------------------- //
// Public:

/// Reply to the sender of the datagram being handled.
///
/// Param:
/// bytes - []const u8 (reply payload, copied)
///
/// Return:
/// - void
pub fn reply(self: *Self, bytes: []const u8) void {
    self.enqueue(self.sender, bytes);
}

/// Reply to an explicit peer.
///
/// Param:
/// peer - *const std.Io.net.IpAddress (destination)
/// bytes - []const u8 (reply payload, copied)
///
/// Return:
/// - void
pub fn replyTo(self: *Self, peer: *const std.Io.net.IpAddress, bytes: []const u8) void {
    self.enqueue(address.ipToSockaddr6(peer.*), bytes);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const builtin = @import("builtin");
const socket_poll = @import("../utils/socket/poll.zig");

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

test "zix udp: Sink, reply queues to the sender" {
    var batch = try SendBatch.init(std.testing.allocator, 4, 64);
    defer batch.deinit();

    const sender = try address.parseBind("127.0.0.1", 9101);
    var sink: Self = .{
        .batch = &batch,
        .fd = NEVER_OPENED,
        .sender = sender,
    };

    sink.reply("pong");

    try std.testing.expectEqual(@as(usize, 1), batch.count);
    try std.testing.expectEqual(sender.port, batch.names[0].port);
    try std.testing.expectEqualStrings("pong", batch.data[0..batch.used]);
}

test "zix udp: Sink, reply copies the bytes" {
    var batch = try SendBatch.init(std.testing.allocator, 4, 64);
    defer batch.deinit();

    var sink: Self = .{
        .batch = &batch,
        .fd = NEVER_OPENED,
        .sender = try address.parseBind("127.0.0.1", 9101),
    };

    var local = "pong".*;
    sink.reply(&local);
    local[0] = 'x';

    try std.testing.expectEqualStrings("pong", batch.data[0..batch.used]);
}

test "zix udp: Sink, replyTo queues to the given peer" {
    var batch = try SendBatch.init(std.testing.allocator, 4, 64);
    defer batch.deinit();

    var sink: Self = .{
        .batch = &batch,
        .fd = NEVER_OPENED,
        .sender = try address.parseBind("127.0.0.1", 9101),
    };

    const peer = try std.Io.net.IpAddress.parse("127.0.0.1", 9202);
    sink.replyTo(&peer, "hi");

    try std.testing.expectEqual(std.mem.nativeToBig(u16, 9202), batch.names[0].port);
}

test "zix udp: Sink, reply into a full batch flushes first" {
    const receiver = try testBind();
    defer receiver.close(std.testing.io);

    const sender = try testBind();
    defer sender.close(std.testing.io);

    var batch = try SendBatch.init(std.testing.allocator, 1, 64);
    defer batch.deinit();
    batch.portable = .{
        .socket = sender,
        .io = std.testing.io,
    };

    var sink: Self = .{
        .batch = &batch,
        .fd = NEVER_OPENED,
        .sender = address.ipToSockaddr6(receiver.address),
    };

    sink.reply("first");
    sink.reply("second");

    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("first", try testReceive(receiver, &buf));
    try std.testing.expectEqual(@as(usize, 1), batch.count);
    try std.testing.expectEqualStrings("second", batch.data[0..batch.used]);
}

test "zix udp: Sink, a reply past the batch buffer is dropped" {
    var batch = try SendBatch.init(std.testing.allocator, 4, 4);
    defer batch.deinit();

    const sender = try testBind();
    defer sender.close(std.testing.io);

    batch.portable = .{
        .socket = sender,
        .io = std.testing.io,
    };

    var sink: Self = .{
        .batch = &batch,
        .fd = NEVER_OPENED,
        .sender = try address.parseBind("127.0.0.1", 9),
    };

    sink.reply("toolong");

    try std.testing.expectEqual(@as(usize, 0), batch.count);
}

test "zix udp: Sink, a failed flush drops the reply" {
    if (comptime builtin.target.os.tag != .linux) return error.SkipZigTest;

    var batch = try SendBatch.init(std.testing.allocator, 1, 64);
    defer batch.deinit();

    var sink: Self = .{
        .batch = &batch,
        .fd = NEVER_OPENED,
        .sender = try address.parseBind("127.0.0.1", 9),
    };

    sink.reply("first");
    sink.reply("second");

    try std.testing.expectEqual(@as(usize, 1), batch.count);
    try std.testing.expectEqualStrings("first", batch.data[0..batch.used]);
}

