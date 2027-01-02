//! ZIX Webrtc media rtcp Packet
//!
//! ### file: src/zix/udp/webrtc/media/rtcp/Packet.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One packet inside a compound, borrowed from the datagram it came in.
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
const PacketType = @import("packet_type.zig").PacketType;

// --------------------------------------------------------- //
// Fields:

/// Set when this packet ends with padding.
has_padding: bool,
/// The 5-bit field after the version, which counts report blocks, sources, or names a
/// feedback format depending on the packet type.
count: u5,
packet_type: PacketType,
/// The whole packet, its common header included.
bytes: []const u8,
/// Everything after the common header.
body: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc media: rtcp Packet, the body starts after the common header" {
    const bytes = [_]u8{ 0x80, 201, 0, 1, 0, 0, 0, 7 };
    const packet: Self = .{
        .has_padding = false,
        .count = 0,
        .packet_type = .RR,
        .bytes = &bytes,
        .body = bytes[4..],
    };

    try std.testing.expectEqual(packet.bytes.len - 4, packet.body.len);
}

test "zix webrtc media: rtcp Packet, count holds 31 blocks at most" {
    const packet: Self = .{
        .has_padding = false,
        .count = std.math.maxInt(u5),
        .packet_type = .RR,
        .bytes = "",
        .body = "",
    };

    try std.testing.expectEqual(@as(u5, 31), packet.count);
}

