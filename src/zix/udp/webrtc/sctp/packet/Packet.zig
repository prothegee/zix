//! ZIX Webrtc sctp packet Packet
//!
//! ### file: src/zix/udp/webrtc/sctp/packet/Packet.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A parsed packet, borrowing the bytes it was read from.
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
const chunk = @import("../chunk.zig");
const packet = @import("../packet.zig");

// --------------------------------------------------------- //
// Fields:

source_port: u16,
destination_port: u16,
verification_tag: u32,
/// The whole packet, common header included.
bytes: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// The chunk region, everything after the common header.
///
/// Return:
/// - []const u8
pub fn region(self: Self) []const u8 {
    return self.bytes[packet.COMMON_HEADER_LEN..];
}

/// Walk the chunks in order.
///
/// Note:
/// - Infallible, because `parse` already validated the framing.
///
/// Return:
/// - chunk.Iterator
pub fn chunks(self: Self) chunk.Iterator {
    return .{ .region = self.region() };
}

/// First chunk of a given type.
///
/// Param:
/// kind - chunk.Type
///
/// Return:
/// - ?chunk.Chunk
pub fn find(self: Self, kind: chunk.Type) ?chunk.Chunk {
    var iterator = self.chunks();

    while (iterator.next()) |item| {
        if (item.kind == kind) return item;
    }

    return null;
}

/// The type of the first chunk, which decides how the packet is handled.
///
/// Note:
/// - Never null. `parse` rejects a packet with no chunks.
///
/// Return:
/// - chunk.Type
pub fn firstChunkType(self: Self) chunk.Type {
    var iterator = self.chunks();

    return iterator.next().?.kind;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

/// A common header, a COOKIE ACK, and a SHUTDOWN COMPLETE.
const TEST_BYTES =
    [_]u8{ 0x13, 0x88, 0x13, 0x88, 0, 0, 0, 1, 0, 0, 0, 0, 11, 0, 0, 4, 14, 0, 0, 4 };

fn testPacket() Self {
    return .{
        .source_port = 5000,
        .destination_port = 5000,
        .verification_tag = 1,
        .bytes = &TEST_BYTES,
    };
}

test "zix webrtc sctp: sctp Packet, the region starts after the common header" {
    try std.testing.expectEqual(
        TEST_BYTES.len - packet.COMMON_HEADER_LEN,
        testPacket().region().len,
    );
}

test "zix webrtc sctp: sctp Packet, firstChunkType is the chunk in front" {
    try std.testing.expectEqual(chunk.Type.COOKIE_ACK, testPacket().firstChunkType());
}

test "zix webrtc sctp: sctp Packet, find reaches a bundled chunk" {
    try std.testing.expect(testPacket().find(.SHUTDOWN_COMPLETE) != null);
    try std.testing.expect(testPacket().find(.DATA) == null);
}

