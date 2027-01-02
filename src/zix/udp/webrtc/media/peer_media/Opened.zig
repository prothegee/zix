//! ZIX Webrtc media peer media Opened
//!
//! ### file: src/zix/udp/webrtc/media/peer_media/Opened.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One opened packet, and the header it arrived with.
//!
//! ### note:
//!
//! - `header` is the SOURCE's own header, before any renumbering. That is what `sealFor` needs,
//!   because each receiver renumbers it differently.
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
const rtp = @import("../rtp.zig");

// --------------------------------------------------------- //
// Fields:

header: rtp.Header,
/// The plain packet, borrowing the caller's buffer.
plain: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc media: Opened, keeps the header beside the plain packet" {
    var buf: [64]u8 = undefined;
    const plain = try rtp.write(&buf, .{
        .payload_type = 96,
        .sequence = 7,
        .timestamp = 90,
        .ssrc = 0x1111,
    }, "frame");
    const opened: Self = .{
        .header = (try rtp.read(plain)).header,
        .plain = plain,
    };

    try std.testing.expectEqual(@as(u32, 0x1111), opened.header.ssrc);
    try std.testing.expect(opened.plain.ptr == &buf);
}

test "zix webrtc media: Opened, a packet with no payload is only a header" {
    var buf: [64]u8 = undefined;
    const plain = try rtp.write(&buf, .{
        .payload_type = 0,
        .sequence = 0,
        .timestamp = 0,
        .ssrc = 0,
    }, "");
    const opened: Self = .{
        .header = (try rtp.read(plain)).header,
        .plain = plain,
    };

    try std.testing.expectEqual(rtp.FIXED_HEADER_LEN, opened.plain.len);
}

