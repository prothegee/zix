//! ZIX Webrtc media rtp Header
//!
//! ### file: src/zix/udp/webrtc/media/rtp/Header.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The header fields a forwarder reads.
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

// --------------------------------------------------------- //
// Fields:

/// Set when the payload ends with a pad count.
has_padding: bool,
/// Set when a header extension follows the CSRC list.
has_extension: bool,
/// How many contributing sources the header names.
csrc_count: u4,
/// Profile-defined, commonly the end of a talkspurt or a frame boundary.
marker: bool,
/// Which format the payload is in. Never interpreted here.
payload_type: u7,
sequence: u16,
timestamp: u32,
/// Which stream the packet belongs to.
ssrc: u32,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const rtp = @import("../rtp.zig");

test "zix webrtc media: rtp Header, read gives back what was written" {
    var buf: [32]u8 = undefined;
    const written = try rtp.write(&buf, .{
        .marker = true,
        .payload_type = 111,
        .sequence = 2,
        .timestamp = 3,
        .ssrc = 4,
    }, "x");
    const header: Self = (try rtp.read(written)).header;

    try std.testing.expect(header.marker);
    try std.testing.expectEqual(@as(u7, 111), header.payload_type);
    try std.testing.expectEqual(@as(u32, 4), header.ssrc);
}

test "zix webrtc media: rtp Header, every number at its largest is kept" {
    var buf: [32]u8 = undefined;
    const written = try rtp.write(&buf, .{
        .payload_type = 127,
        .sequence = std.math.maxInt(u16),
        .timestamp = std.math.maxInt(u32),
        .ssrc = std.math.maxInt(u32),
    }, "");
    const header: Self = (try rtp.read(written)).header;

    try std.testing.expectEqual(@as(u16, 65535), header.sequence);
    try std.testing.expectEqual(@as(u32, 0xFFFF_FFFF), header.timestamp);
}

