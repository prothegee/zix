//! ZIX example tcp server
//!
//! ### file: examples/tcp_server.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Framed TCP server example: replies to every length-prefixed frame with a
//! fixed greeting.
//!
//! ### note:
//!
//! Frame format: [u32 payload_len, big-endian][payload bytes]. On Linux the
//! callback runs on the io_uring ring (.URING), elsewhere on .ASYNC.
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
const zix = @import("zix");

const builtin = @import("builtin");

// --------------------------------------------------------- //

const IP: []const u8 = "127.0.0.1";
const PORT: u16 = 9043;
const WORKERS: usize = 0;
const DISPATCH_MODEL: zix.Tcp.DispatchModel =
    if (builtin.os.tag == .linux) .URING else .ASYNC;

const GREETING: []const u8 = "Hello from zix TCP Server";

// --------------------------------------------------------- //

// nc usage: printf '\x00\x00\x00\x02hi' | nc -q 1 127.0.0.1 9043 | tail -c +5
fn frameHandler(_: []const u8, fd: std.posix.fd_t) void {
    zix.Tcp.frameRespond(fd, GREETING) catch |err| switch (err) {
        // The peer is gone, the server closes the connection.
        else => {},
    };
}

// --------------------------------------------------------- //

pub fn main(init: std.process.Init) !void {
    var server = try zix.Tcp.Server.initFramed(frameHandler, .{
        .io = init.io,
        .ip = IP,
        .port = PORT,
        .workers = WORKERS,
        .dispatch_model = DISPATCH_MODEL,
    });
    defer server.deinit();

    try server.run();
}

