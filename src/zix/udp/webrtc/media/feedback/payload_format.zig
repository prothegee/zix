//! ZIX Webrtc media feedback payload format
//!
//! ### file: src/zix/udp/webrtc/media/feedback/payload_format.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Payload specific feedback formats (RFC 4585 6.3).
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
const TransportFormat = @import("transport_format.zig").TransportFormat;
const feedback = @import("../feedback.zig");
const rtcp = @import("../rtcp.zig");

// --------------------------------------------------------- //
// Public:

/// Payload specific feedback formats (RFC 4585 6.3).
pub const PayloadFormat = enum(u5) {
    /// Picture loss indication, asking the sender for a fresh keyframe.
    PLI = 1,
    /// Slice loss indication.
    SLI = 2,
    /// Reference picture selection indication.
    RPSI = 3,
    /// Application layer feedback, whose body this file does not read.
    AFB = 15,
    _,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn firstPacket(compound: []const u8) !rtcp.Packet {
    var walk = try rtcp.begin(compound);

    return walk.next() orelse error.TestUnexpectedResult;
}

test "zix webrtc media: feedback writePictureLoss, it carries no control information" {
    var buf: [16]u8 = undefined;
    const written = try feedback.writePictureLoss(&buf, 0xDEADBEEF, 0x0BADF00D);
    const packet = try firstPacket(written);
    const parsed = try feedback.read(packet);

    try std.testing.expectEqual(feedback.HEADER_LEN, written.len);
    try std.testing.expectEqual(PayloadFormat.PLI, try feedback.payloadFormat(packet));
    try std.testing.expectEqual(@as(u32, 0xDEADBEEF), parsed.sender_ssrc);
    try std.testing.expectEqual(@as(u32, 0x0BADF00D), parsed.media_ssrc);
    try std.testing.expectEqual(@as(usize, 0), parsed.fci.len);
}

test "zix webrtc media: feedback, both feedback types sit in one compound datagram" {
    // A browser sends a receiver report, a NACK, and a picture loss indication together, and all
    // three have to come back out of one walk.
    var buf: [64]u8 = @splat(0);
    const report = [_]u8{ 0x80, 201, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01 };

    @memcpy(buf[0..8], &report);

    var nack_buf: [16]u8 = undefined;
    const nack = try feedback.writeNack(&nack_buf, 1, 2, &.{5});
    @memcpy(buf[8 .. 8 + nack.len], nack);

    var pli_buf: [12]u8 = undefined;
    const pli = try feedback.writePictureLoss(&pli_buf, 1, 2);
    @memcpy(buf[8 + nack.len ..][0..pli.len], pli);

    var walk = try rtcp.begin(buf[0 .. 8 + nack.len + pli.len]);

    try std.testing.expectEqual(rtcp.PacketType.RR, walk.next().?.packet_type);

    const nack_packet = walk.next().?;
    try std.testing.expectEqual(TransportFormat.NACK, try feedback.transportFormat(nack_packet));

    const pli_packet = walk.next().?;
    try std.testing.expectEqual(PayloadFormat.PLI, try feedback.payloadFormat(pli_packet));
    try std.testing.expect(walk.next() == null);
}

