//! ZIX Webrtc sdp media offer kind
//!
//! ### file: src/zix/udp/webrtc/sdp/media_offer/kind.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What kind of media a section carries.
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
const direction = @import("../direction.zig");
const media = @import("../media.zig");
const media_offer = @import("../media_offer.zig");
const session = @import("../session.zig");

// --------------------------------------------------------- //
// Public:

/// What kind of media a section carries.
pub const Kind = enum {
    AUDIO,
    VIDEO,

    /// The media type this appears under.
    ///
    /// Return:
    /// - []const u8
    pub fn name(self: Kind) []const u8 {
        return switch (self) {
            .AUDIO => media.AUDIO_MEDIA,
            .VIDEO => media.VIDEO_MEDIA,
        };
    }
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

/// An offer in the shape a browser sends one for a camera and a microphone.
const browser_offer: []const u8 =
    "v=0\r\n" ++
    "o=- 4611731400430051336 2 IN IP4 127.0.0.1\r\n" ++
    "s=-\r\n" ++
    "t=0 0\r\n" ++
    "a=group:BUNDLE 0 1\r\n" ++
    "m=audio 9 UDP/TLS/RTP/SAVPF 111 0\r\n" ++
    "c=IN IP4 0.0.0.0\r\n" ++
    "a=mid:0\r\n" ++
    "a=sendrecv\r\n" ++
    "a=rtcp-mux\r\n" ++
    "a=rtpmap:111 opus/48000/2\r\n" ++
    "a=fmtp:111 minptime=10;useinbandfec=1\r\n" ++
    "a=rtcp-fb:111 transport-cc\r\n" ++
    "m=video 9 UDP/TLS/RTP/SAVPF 96 97\r\n" ++
    "c=IN IP4 0.0.0.0\r\n" ++
    "a=mid:1\r\n" ++
    "a=sendonly\r\n" ++
    "a=rtcp-mux\r\n" ++
    "a=rtpmap:96 VP8/90000\r\n" ++
    "a=rtcp-fb:96 nack\r\n" ++
    "a=rtcp-fb:96 nack pli\r\n" ++
    "a=rtpmap:97 rtx/90000\r\n" ++
    "a=fmtp:97 apt=96\r\n";

fn sectionAt(text: []const u8, index: usize) !struct { session.Description, session.Section } {
    const description = try session.parse(text);
    const section = description.section(index) orelse return error.TestUnexpectedResult;

    return .{ description, section };
}

test "zix webrtc sdp: media offer read, an audio section reads down to what an answer needs" {
    const found = try sectionAt(browser_offer, 0);
    const parsed = try media_offer.read(found[0], found[1]);

    try std.testing.expectEqual(Kind.AUDIO, parsed.kind);
    try std.testing.expectEqualStrings("0", parsed.mid.?);
    try std.testing.expectEqual(direction.Direction.SENDRECV, parsed.direction);
    try std.testing.expect(parsed.rtcp_mux);
    try std.testing.expect(!parsed.rejected);
    try std.testing.expectEqual(@as(usize, 2), parsed.formats.len);
    try std.testing.expect(parsed.isCarryable());
}

test "zix webrtc sdp: media offer read, a video section reads its own direction and formats" {
    const found = try sectionAt(browser_offer, 1);
    const parsed = try media_offer.read(found[0], found[1]);

    try std.testing.expectEqual(Kind.VIDEO, parsed.kind);
    try std.testing.expectEqualStrings("1", parsed.mid.?);
    try std.testing.expectEqual(direction.Direction.SENDONLY, parsed.direction);

    // Three listed, one of them a retransmission stream.
    try std.testing.expectEqual(@as(usize, 2), parsed.formats.len);
    try std.testing.expectEqual(@as(usize, 1), parsed.formats.codecCount());
    try std.testing.expect(parsed.formats.find(97).?.is_retransmission);
}

test "zix webrtc sdp: media offer read, both sections of a bundled offer read independently" {
    const description = try session.parse(browser_offer);

    try std.testing.expectEqual(@as(usize, 2), description.sectionCount());

    const audio = try media_offer.read(description, description.section(0).?);
    const video = try media_offer.read(description, description.section(1).?);

    try std.testing.expectEqual(Kind.AUDIO, audio.kind);
    try std.testing.expectEqual(Kind.VIDEO, video.kind);
    try std.testing.expect(audio.direction != video.direction);
    try std.testing.expectEqualStrings("audio", audio.kind.name());
    try std.testing.expectEqualStrings("video", video.kind.name());
}

