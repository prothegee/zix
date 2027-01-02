//! ZIX Webrtc media rtcp packet type
//!
//! ### file: src/zix/udp/webrtc/media/rtcp/packet_type.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What kind of control packet this is (RFC 3550 12.1, RFC 4585 6.1, RFC 3611 2).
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
const rtcp = @import("../rtcp.zig");

// --------------------------------------------------------- //
// Public:

/// What kind of control packet this is (RFC 3550 12.1, RFC 4585 6.1, RFC 3611 2).
pub const PacketType = enum(u8) {
    /// Sender report, from a source that is also sending media.
    SR = 200,
    /// Receiver report, from a source that is only listening.
    RR = 201,
    /// Source description, which carries the CNAME.
    SDES = 202,
    /// A source leaving the session.
    BYE = 203,
    /// Application defined.
    APP = 204,
    /// Transport layer feedback (RFC 4585 6.2).
    RTPFB = 205,
    /// Payload specific feedback (RFC 4585 6.3).
    PSFB = 206,
    /// Extended report (RFC 3611).
    XR = 207,
    _,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

/// A receiver report with no report blocks: 4 header bytes plus the sender identifier.
const empty_report: [8]u8 = .{ 0x80, 201, 0x00, 0x01, 0xDE, 0xAD, 0xBE, 0xEF };

/// A source description with one chunk, padded out to a whole number of words.
const sdes: [12]u8 = .{ 0x81, 202, 0x00, 0x02, 0xDE, 0xAD, 0xBE, 0xEF, 0x01, 0x02, 0x41, 0x00 };

test "zix webrtc media: rtcp begin, a compound datagram walks packet by packet" {
    var buf: [20]u8 = undefined;
    @memcpy(buf[0..8], &empty_report);
    @memcpy(buf[8..20], &sdes);

    var walk = try rtcp.begin(&buf);

    const first = walk.next().?;
    try std.testing.expectEqual(PacketType.RR, first.packet_type);
    try std.testing.expectEqual(@as(u5, 0), first.count);
    try std.testing.expectEqual(@as(usize, 8), first.bytes.len);
    try std.testing.expectEqual(@as(usize, 4), first.body.len);

    const second = walk.next().?;
    try std.testing.expectEqual(PacketType.SDES, second.packet_type);
    try std.testing.expectEqual(@as(u5, 1), second.count);
    try std.testing.expectEqual(@as(usize, 12), second.bytes.len);

    try std.testing.expect(walk.next() == null);
    try std.testing.expectEqual(@as(usize, 2), rtcp.count(&buf));
}

test "zix webrtc media: rtcp begin, the second packet is not dropped" {
    // The failure this guards against: a reader that handles only the first packet of a compound
    // never sees the SDES, so it never learns the peer's CNAME.
    var buf: [20]u8 = undefined;
    @memcpy(buf[0..8], &empty_report);
    @memcpy(buf[8..20], &sdes);

    var walk = try rtcp.begin(&buf);
    _ = walk.next();

    try std.testing.expectEqual(PacketType.SDES, walk.next().?.packet_type);
}

test "zix webrtc media: rtcp writeHeader, what was written reads back the same" {
    var buf: [8]u8 = @splat(0);
    try rtcp.writeHeader(&buf, .RR, 0, 4);

    std.mem.writeInt(u32, buf[4..8], 0xDEADBEEF, .big);

    try std.testing.expectEqualSlices(u8, &empty_report, &buf);

    var walk = try rtcp.begin(&buf);
    const first = walk.next().?;

    try std.testing.expectEqual(PacketType.RR, first.packet_type);
    try std.testing.expectEqual(@as(u32, 0xDEADBEEF), try rtcp.senderSsrc(&buf));
}

test "zix webrtc media: rtcp writeHeader, the count field takes all five bits" {
    var buf: [4]u8 = undefined;
    try rtcp.writeHeader(&buf, .PSFB, 31, 0);

    var walk = try rtcp.begin(&buf);
    const first = walk.next().?;

    try std.testing.expectEqual(@as(u5, 31), first.count);
    try std.testing.expectEqual(PacketType.PSFB, first.packet_type);
    try std.testing.expect(!first.has_padding);
}

