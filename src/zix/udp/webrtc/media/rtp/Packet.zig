//! ZIX Webrtc media rtp Packet
//!
//! ### file: src/zix/udp/webrtc/media/rtp/Packet.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One parsed packet, borrowed from the datagram it came in.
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
const Header = @import("Header.zig");
const rtp = @import("../rtp.zig");

// --------------------------------------------------------- //
// Fields:

header: Header,
/// Bytes from the start through the CSRC list and any header extension.
header_len: usize,
/// The contributing source list, four bytes per entry, empty when there is none.
csrc: []const u8,
/// The header extension body, without its profile and length, null when there is none.
extension: ?[]const u8,
/// The profile number an extension carries, null when there is none.
extension_profile: ?u16,
/// Everything after the header, padding included. This is what SRTP encrypts.
payload: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// What `unpadded` can raise.
pub const PaddingError = error{
    /// The pad count is zero, or claims more bytes than the payload holds.
    ZixWebrtc_MediaRtpPacket_BadPadding,
};

pub const Error = PaddingError;

/// The payload with any padding removed (RFC 3550 5.1).
///
/// Note:
/// - Only meaningful on a packet that is already in the clear. On a protected packet the last
///   byte is ciphertext, so the count read out of it is a random number.
///
/// Return:
/// - []const u8
/// - Error.ZixWebrtc_MediaRtpPacket_BadPadding for a zero count or one longer than the payload
pub fn unpadded(self: Self) PaddingError![]const u8 {
    if (!self.header.has_padding) return self.payload;
    if (self.payload.len == 0) return PaddingError.ZixWebrtc_MediaRtpPacket_BadPadding;

    const count = self.payload[self.payload.len - 1];

    if (count == 0 or
        count > self.payload.len) return PaddingError.ZixWebrtc_MediaRtpPacket_BadPadding;

    return self.payload[0 .. self.payload.len - count];
}

/// One contributing source by position.
///
/// Param:
/// index - usize
///
/// Return:
/// - ?u32
pub fn contributingSource(self: Self, index: usize) ?u32 {
    if (index >= self.header.csrc_count) return null;

    return std.mem.readInt(u32, self.csrc[index * rtp.CSRC_LEN ..][0..4], .big);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testPacket(payload: []const u8, has_padding: bool, csrc: []const u8) Self {
    return .{
        .header = .{
            .has_padding = has_padding,
            .has_extension = false,
            .csrc_count = @intCast(csrc.len / rtp.CSRC_LEN),
            .marker = false,
            .payload_type = 96,
            .sequence = 1,
            .timestamp = 1,
            .ssrc = 1,
        },
        .header_len = rtp.FIXED_HEADER_LEN + csrc.len,
        .csrc = csrc,
        .extension = null,
        .extension_profile = null,
        .payload = payload,
    };
}

test "zix webrtc media: rtp Packet, unpadded without padding is the payload" {
    try std.testing.expectEqualStrings("abc", try testPacket("abc", false, "").unpadded());
}

test "zix webrtc media: rtp Packet, unpadded takes the counted bytes off" {
    try std.testing.expectEqualStrings(
        "abc",
        try testPacket("abc\x00\x02", true, "").unpadded(),
    );
}

test "zix webrtc media: rtp Packet, a padding count of 0 is refused" {
    try std.testing.expectError(
        PaddingError.ZixWebrtc_MediaRtpPacket_BadPadding,
        testPacket("abc\x00", true, "").unpadded(),
    );
}

test "zix webrtc media: rtp Packet, a padding count past the payload is refused" {
    try std.testing.expectError(
        PaddingError.ZixWebrtc_MediaRtpPacket_BadPadding,
        testPacket("\x02", true, "").unpadded(),
    );
    try std.testing.expectError(
        PaddingError.ZixWebrtc_MediaRtpPacket_BadPadding,
        testPacket("", true, "").unpadded(),
    );
}

test "zix webrtc media: rtp Packet, contributingSource stops at the list end" {
    const packet = testPacket("", false, &.{ 0, 0, 0, 5, 0, 0, 0, 6 });

    try std.testing.expectEqual(@as(?u32, 5), packet.contributingSource(0));
    try std.testing.expectEqual(@as(?u32, 6), packet.contributingSource(1));
    try std.testing.expectEqual(@as(?u32, null), packet.contributingSource(2));
}

