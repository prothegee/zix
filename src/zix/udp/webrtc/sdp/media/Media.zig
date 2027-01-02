//! ZIX Webrtc sdp media Media
//!
//! ### file: src/zix/udp/webrtc/sdp/media/Media.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One `m=` line, borrowed from the description it came from.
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
const media_mod = @import("../media.zig");

// --------------------------------------------------------- //
// Fields:

/// "application", "audio", "video", and so on.
media: []const u8,
/// The transport port, which is not the SCTP port.
port: u16,
/// How many consecutive ports the section covers, from the `port/count` form.
port_count: ?u16,
proto: []const u8,
/// The format list as it stands, space separated.
formats: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Whether the section was refused.
///
/// Return:
/// - bool
pub fn isRejected(self: Self) bool {
    return self.port == media_mod.REJECTED_PORT;
}

/// Whether this section describes a WebRTC data channel.
///
/// Return:
/// - bool
pub fn isDataChannel(self: Self) bool {
    if (!std.mem.eql(u8, self.media, media_mod.DATA_CHANNEL_MEDIA)) return false;
    if (!std.mem.eql(u8, self.proto, media_mod.DATA_CHANNEL_PROTO)) return false;

    return std.mem.eql(u8, self.formats, media_mod.DATA_CHANNEL_FORMAT);
}

/// Whether this section describes WebRTC audio or video.
///
/// Note:
/// - The transport is checked as well as the media type. An `m=audio` over a plain RTP
///   profile is a session with no encryption, which is not one a WebRTC endpoint answers.
///
/// Return:
/// - bool
pub fn isRtpMedia(self: Self) bool {
    if (!std.mem.eql(u8, self.proto, media_mod.RTP_PROTO)) return false;

    return std.mem.eql(
        u8,
        self.media,
        media_mod.AUDIO_MEDIA,
    ) or std.mem.eql(u8, self.media, media_mod.VIDEO_MEDIA);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testMedia(kind: []const u8, port: u16, proto: []const u8, formats: []const u8) Self {
    return .{
        .media = kind,
        .port = port,
        .port_count = null,
        .proto = proto,
        .formats = formats,
    };
}

test "zix webrtc sdp: Media, a data channel section needs all three names" {
    const proto = media_mod.DATA_CHANNEL_PROTO;
    const format = media_mod.DATA_CHANNEL_FORMAT;

    try std.testing.expect(testMedia("application", 9, proto, format).isDataChannel());
    try std.testing.expect(!testMedia("audio", 9, proto, format).isDataChannel());
    try std.testing.expect(!testMedia("application", 9, "TCP", format).isDataChannel());
    try std.testing.expect(!testMedia("application", 9, proto, "other").isDataChannel());
}

test "zix webrtc sdp: Media, audio over plain rtp is not WebRTC media" {
    try std.testing.expect(testMedia("audio", 9, media_mod.RTP_PROTO, "111").isRtpMedia());
    try std.testing.expect(testMedia("video", 9, media_mod.RTP_PROTO, "96").isRtpMedia());
    try std.testing.expect(!testMedia("audio", 9, "RTP/AVP", "0").isRtpMedia());
    try std.testing.expect(!testMedia("text", 9, media_mod.RTP_PROTO, "98").isRtpMedia());
}

test "zix webrtc sdp: Media, port 0 is a refused section" {
    try std.testing.expect(testMedia("audio", 0, media_mod.RTP_PROTO, "111").isRejected());
    try std.testing.expect(!testMedia("audio", 9, media_mod.RTP_PROTO, "111").isRejected());
}

