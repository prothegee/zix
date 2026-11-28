//! ZIX Udp serve
//!
//! ### file: src/zix/udp/serve.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Serves one received datagram to the raw handler, shared by every raw
//! dispatch model.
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
const Datagram = @import("datagram/Datagram.zig");
const HandlerFn = @import("handler.zig").HandlerFn;
const SendBatch = @import("datagram/SendBatch.zig");
const Sink = @import("Sink.zig");
const address = @import("datagram/address.zig");

// --------------------------------------------------------- //
// Public:

/// Hand one datagram to handler, with its peer and a Sink over tx.
///
/// Param:
/// handler - comptime HandlerFn (the raw handler)
/// datagram - Datagram (received bytes and sender)
/// tx - *SendBatch (the worker send batch the replies go into)
/// fd - std.posix.socket_t (socket a mid-handler flush sends on)
///
/// Return:
/// - void
pub fn serveDatagram(
    comptime handler: HandlerFn,
    datagram: Datagram,
    tx: *SendBatch,
    fd: std.posix.socket_t,
) void {
    const peer = address.sockaddr6ToIp(datagram.from);
    var sink: Sink = .{
        .batch = tx,
        .fd = fd,
        .sender = datagram.from,
    };

    handler(datagram.data, &peer, &sink);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const builtin = @import("builtin");

/// A descriptor that was never opened.
const NEVER_OPENED: std.posix.socket_t = if (builtin.target.os.tag == .windows)
    std.os.windows.INVALID_HANDLE_VALUE
else
    -1;

/// Port of the last peer testRecordPeer saw.
var test_last_port: u16 = 0;

fn testEcho(datagram: []const u8, _: *const std.Io.net.IpAddress, sink: *Sink) void {
    sink.reply(datagram);
}

fn testRecordPeer(_: []const u8, peer: *const std.Io.net.IpAddress, _: *Sink) void {
    test_last_port = peer.getPort();
}

test "zix udp: serve, serveDatagram hands the bytes to the handler" {
    var tx = try SendBatch.init(std.testing.allocator, 2, 32);
    defer tx.deinit();

    const datagram: Datagram = .{
        .data = "ping",
        .from = try address.parseBind("127.0.0.1", 9101),
    };

    serveDatagram(testEcho, datagram, &tx, NEVER_OPENED);

    try std.testing.expectEqualStrings("ping", tx.data[0..tx.used]);
}

test "zix udp: serve, serveDatagram replies to the sender" {
    var tx = try SendBatch.init(std.testing.allocator, 2, 32);
    defer tx.deinit();

    const from = try address.parseBind("127.0.0.1", 9101);
    const datagram: Datagram = .{
        .data = "ping",
        .from = from,
    };

    serveDatagram(testEcho, datagram, &tx, NEVER_OPENED);

    try std.testing.expectEqual(from.port, tx.names[0].port);
}

test "zix udp: serve, serveDatagram presents the peer as an IpAddress" {
    var tx = try SendBatch.init(std.testing.allocator, 2, 32);
    defer tx.deinit();

    const datagram: Datagram = .{
        .data = "",
        .from = try address.parseBind("127.0.0.1", 9303),
    };

    serveDatagram(testRecordPeer, datagram, &tx, NEVER_OPENED);

    try std.testing.expectEqual(@as(u16, 9303), test_last_port);
}

test "zix udp: serve, serveDatagram passes an empty datagram through" {
    var tx = try SendBatch.init(std.testing.allocator, 2, 32);
    defer tx.deinit();

    const datagram: Datagram = .{
        .data = "",
        .from = try address.parseBind("127.0.0.1", 9101),
    };

    serveDatagram(testEcho, datagram, &tx, NEVER_OPENED);

    try std.testing.expectEqual(@as(usize, 1), tx.count);
    try std.testing.expectEqual(@as(usize, 0), tx.used);
}

