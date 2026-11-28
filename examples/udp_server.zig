//! ZIX example udp server
//!
//! ### file: examples/udp_server.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Typed UDP server: relays every packet to every connected client.
//!
//! ### note:
//!
//! Packet is defined by the application, not by zix. It must be an extern
//! struct, and every client must use the exact same definition. Run two or
//! more udp_client instances to see the broadcast.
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

/// Wire packet. 'packet_type' because 'type' is a Zig keyword.
const Packet = extern struct {
    id: [16]u8,
    packet_type: i32,
    register: u32,
    position: [3]f64,
};

const IP: []const u8 = "127.0.0.1";
const PORT: u16 = 9054;

const MyServer = zix.Udp.Server(Packet);

// --------------------------------------------------------- //

// Usage (every flag optional, --ip and --port are read by the server):
// zig build zix-example-udp_server
// ./zig-out/bin/zix-example-udp_server-<triplet>-<mode> --ip 127.0.0.1 --port 9054
pub fn main(init: std.process.Init) !void {
    // Uncomment to attach a console logger (connect, disconnect, per packet):
    // var logger = try zix.Logger.init(std.heap.smp_allocator, .{
    //     .console = .ALWAYS,
    //     .console_min_level = .INFO,
    // });
    // defer logger.deinit();

    var server = try MyServer.init(.{
        .io = init.io,
        .allocator = std.heap.smp_allocator,
        .ip = IP,
        .port = PORT,
        .allow_args = true,
        // The typed server is one receive loop, only .ASYNC applies.
        .dispatch_model = .ASYNC,
        // Must match every client.
        .endianness = .LITTLE,
        .broadcast = true,
        .auto_ack = false,
        .auto_echo = false,
        .error_report = false,
        .conn_timeout_ms = 5000,
        .poll_timeout_ms = 2000,
        // .logger = &logger,
    }, init.minimal.args);
    defer server.deinit();

    try server.run();
}

