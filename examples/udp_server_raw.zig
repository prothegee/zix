//! ZIX example udp raw server
//!
//! ### file: examples/udp_server_raw.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Raw UDP echo server: every datagram goes straight back to its sender.
//!
//! ### note:
//!
//! Unlike zix.Udp.Server(Packet) there is no fixed packet struct: the handler
//! gets the datagram bytes as they are. Replies are coalesced and leave as one
//! sendmmsg per received batch on Linux.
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

// --------------------------------------------------------- //

const IP: []const u8 = "127.0.0.1";
const PORT: u16 = 9064;

// --------------------------------------------------------- //

// nc usage: printf 'hello' | nc -u -w1 127.0.0.1 9064
fn handler(datagram: []const u8, _: *const std.Io.net.IpAddress, sink: *zix.Udp.Sink) void {
    sink.reply(datagram);
}

const EchoServer = zix.Udp.Raw(handler);

// --------------------------------------------------------- //

// Usage (every flag optional, --ip and --port are read by the server):
// zig build zix-example-udp_server_raw
// ./zig-out/bin/zix-example-udp_server_raw-<triplet>-<mode> --ip 127.0.0.1 --port 9064
pub fn main(init: std.process.Init) !void {
    var server = try EchoServer.init(.{
        .io = init.io,
        .allocator = std.heap.smp_allocator,
        .ip = IP,
        .port = PORT,
        .allow_args = true,
        // .ASYNC is one worker, .EPOLL and .URING are one worker per CPU (Linux).
        .dispatch_model = .ASYNC,
        .recv_batch = 32,
        .send_batch = 32,
        .max_recv_buf = 1500,
    }, init.minimal.args);
    defer server.deinit();

    try server.run();
}

