//! ZIX Webrtc media feedback transport format
//!
//! ### file: src/zix/udp/webrtc/media/feedback/transport_format.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Transport layer feedback formats (RFC 4585 6.2).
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
const feedback = @import("../feedback.zig");
const rtcp = @import("../rtcp.zig");

// --------------------------------------------------------- //
// Public:

/// Transport layer feedback formats (RFC 4585 6.2).
pub const TransportFormat = enum(u5) {
    /// Generic negative acknowledgement, naming packets that did not arrive.
    NACK = 1,
    _,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn firstPacket(compound: []const u8) !rtcp.Packet {
    var walk = try rtcp.begin(compound);

    return walk.next() orelse error.TestUnexpectedResult;
}

test "zix webrtc media: feedback read, a nack packet reads its two identifiers" {
    var buf: [32]u8 = undefined;
    const written = try feedback.writeNack(&buf, 0xDEADBEEF, 0x0BADF00D, &.{100});
    const packet = try firstPacket(written);
    const parsed = try feedback.read(packet);

    try std.testing.expectEqual(@as(u32, 0xDEADBEEF), parsed.sender_ssrc);
    try std.testing.expectEqual(@as(u32, 0x0BADF00D), parsed.media_ssrc);
    try std.testing.expectEqual(TransportFormat.NACK, try feedback.transportFormat(packet));
    try std.testing.expectEqual(@as(usize, 4), parsed.fci.len);
}

