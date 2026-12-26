//! ZIX Http3 quic FlightPacket
//!
//! ### file: src/zix/udp/http3/quic/FlightPacket.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One Initial or Handshake packet the server owes the client until it is
//! acknowledged.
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
const Space = @import("space.zig").Space;

// --------------------------------------------------------- //
// Fields:

/// The held payload, a slot of the worker ReplyPool.
slot: u16,
/// The packet number space it is sent in.
space: Space,
/// True until it goes out, and again once it is declared lost.
waiting: bool = true,
/// The packet number of the latest send.
packet_number: u32 = 0,
/// Monotonic time of the latest send in microseconds.
send_time_us: u64 = 0,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Record that the packet went out.
///
/// Param:
/// packet_number - u32 (the number it was sealed with)
/// now_us - u64 (monotonic time)
///
/// Return:
/// - void
pub fn markSent(self: *Self, packet_number: u32, now_us: u64) void {
    self.packet_number = packet_number;
    self.send_time_us = now_us;
    self.waiting = false;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: FlightPacket, a new packet waits to be sent" {
    const packet: Self = .{
        .slot = 3,
        .space = .handshake,
    };

    try std.testing.expect(packet.waiting);
}

test "zix http3 quic: FlightPacket, markSent keeps the latest number" {
    var packet: Self = .{
        .slot = 3,
        .space = .initial,
    };

    packet.markSent(0, 100);
    packet.markSent(4, 900);

    try std.testing.expect(!packet.waiting);
    try std.testing.expectEqual(@as(u32, 4), packet.packet_number);
    try std.testing.expectEqual(@as(u64, 900), packet.send_time_us);
}

