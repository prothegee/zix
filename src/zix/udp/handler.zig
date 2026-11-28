//! ZIX Udp handler
//!
//! ### file: src/zix/udp/handler.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The raw UDP handler contract: one call per datagram, with the bytes, the
//! peer, and a Sink to reply through.
//!
//! ### note:
//!
//! datagram and peer are valid only during the call. Reply through the sink,
//! it copies the bytes.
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
const Sink = @import("Sink.zig");

// --------------------------------------------------------- //
// Public:

/// Raw datagram handler: fn (datagram, peer, sink) void.
pub const HandlerFn = *const fn (
    datagram: []const u8,
    peer: *const std.Io.net.IpAddress,
    sink: *Sink,
) void;

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const builtin = @import("builtin");
const SendBatch = @import("datagram/SendBatch.zig");
const address = @import("datagram/address.zig");

/// A descriptor that was never opened.
const NEVER_OPENED: std.posix.socket_t = if (builtin.target.os.tag == .windows)
    std.os.windows.INVALID_HANDLE_VALUE
else
    -1;

fn testEcho(datagram: []const u8, peer: *const std.Io.net.IpAddress, sink: *Sink) void {
    _ = peer;
    sink.reply(datagram);
}

fn testIgnore(_: []const u8, _: *const std.Io.net.IpAddress, _: *Sink) void {}

test "zix udp: handler, a matching function is a HandlerFn" {
    const handler: HandlerFn = testEcho;

    try std.testing.expect(handler == &testEcho);
}

test "zix udp: handler, a HandlerFn replies through the sink" {
    var batch = try SendBatch.init(std.testing.allocator, 2, 32);
    defer batch.deinit();

    var sink: Sink = .{
        .batch = &batch,
        .fd = NEVER_OPENED,
        .sender = try address.parseBind("127.0.0.1", 9101),
    };
    const peer = try std.Io.net.IpAddress.parse("127.0.0.1", 9101);

    const handler: HandlerFn = testEcho;
    handler("ping", &peer, &sink);

    try std.testing.expectEqualStrings("ping", batch.data[0..batch.used]);
}

test "zix udp: handler, a HandlerFn may reply nothing" {
    var batch = try SendBatch.init(std.testing.allocator, 2, 32);
    defer batch.deinit();

    var sink: Sink = .{
        .batch = &batch,
        .fd = NEVER_OPENED,
        .sender = try address.parseBind("127.0.0.1", 9101),
    };
    const peer = try std.Io.net.IpAddress.parse("127.0.0.1", 9101);

    const handler: HandlerFn = testIgnore;
    handler("ping", &peer, &sink);

    try std.testing.expectEqual(@as(usize, 0), batch.count);
}

