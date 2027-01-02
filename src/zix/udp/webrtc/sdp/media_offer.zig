//! ZIX Webrtc sdp media offer
//!
//! ### file: src/zix/udp/webrtc/sdp/media_offer.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! WebRTC media section reader (RFC 8829 5.9, RFC 3264 6.1, RFC 5761 5.1.3).
//!
//! ### note:
//!
//! - A section this endpoint will not carry is still read. Every section of an offer has to be
//!   answered, even if the answer is a refusal (RFC 3264 6), so a reader that gives up on an
//!   unsupported section leaves the answer with the wrong number of sections.
//! - RTP and RTCP have to share the port. zix demuxes STUN, DTLS, and media on one socket and
//!   has no second port to offer, so a section without `a=rtcp-mux` is one it cannot carry
//!   (RFC 5761 5.1.3, RFC 8834 4.5). That is recorded rather than treated as an error, so the
//!   answer can refuse the section properly.
//! - The direction is read from the section and then the session level, and defaults to
//!   sendrecv. See direction.zig for why the default is not a guess.
//! - Everything borrows the offer text.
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
const attribute = @import("attribute.zig");
const direction = @import("direction.zig");
const format = @import("format.zig");
const media = @import("media.zig");
const session = @import("session.zig");

// --------------------------------------------------------- //
// Private:

/// Map a format error onto the same condition of this module.
fn formatError(err: format.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_SdpFormat_BadPayloadType => Error.ZixWebrtc_SdpMediaOffer_BadPayloadType,
        error.ZixWebrtc_SdpFormat_TooManyFormats => Error.ZixWebrtc_SdpMediaOffer_TooManyFormats,
    };
}

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// A format field that is not a payload type number.
    ZixWebrtc_SdpMediaOffer_BadPayloadType,
    /// The `m=` line does not frame, or its port does not fit.
    ZixWebrtc_SdpMediaOffer_Malformed,
    /// More formats than format.MAX_FORMATS.
    ZixWebrtc_SdpMediaOffer_TooManyFormats,
};

/// The attribute that says RTP and RTCP share one port (RFC 5761 5.1.3).
pub const RTCP_MUX: []const u8 = "rtcp-mux";

/// One offered media section, read down to what an answer needs.
pub const MediaOffer = @import("media_offer/MediaOffer.zig");

/// What kind of media a section carries.
pub const Kind = @import("media_offer/kind.zig").Kind;

/// Whether a section is one this file reads.
///
/// Param:
/// section - session.Section
///
/// Return:
/// - bool
pub fn isMediaSection(section: session.Section) bool {
    const media_line = section.mediaLine() catch |err| switch (err) {
        else => return false,
    };

    return media_line.isRtpMedia();
}

/// Read one offered audio or video section.
///
/// Param:
/// description - session.Description (for the session level fallback)
/// section - session.Section (an RTP media section, borrowed)
///
/// Return:
/// - MediaOffer borrowing the description
/// - Error.ZixWebrtc_SdpMediaOffer_Malformed, Error.ZixWebrtc_SdpMediaOffer_BadPayloadType,
///   Error.ZixWebrtc_SdpMediaOffer_TooManyFormats
pub fn read(description: session.Description, section: session.Section) Error!MediaOffer {
    const media_line = section.mediaLine() catch |err| switch (err) {
        else => return Error.ZixWebrtc_SdpMediaOffer_Malformed,
    };
    const kind: Kind = if (std.mem.eql(
        u8,
        media_line.media,
        media.VIDEO_MEDIA,
    )) .VIDEO else .AUDIO;

    return .{
        .section = section,
        .media_line = media_line,
        .kind = kind,
        .mid = attribute.findValue(section.text, "mid"),
        .direction = direction.of(section.text, description.session),
        .rtcp_mux = attribute.has(section.text, RTCP_MUX),
        .rejected = media_line.isRejected(),
        .formats = format.read(
            section.text,
            media_line.formats,
        ) catch |err| return formatError(err),
    };
}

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

test "zix webrtc sdp: media offer read, feedback support carries per format" {
    const found = try sectionAt(browser_offer, 1);
    const parsed = try read(found[0], found[1]);
    const vp8 = parsed.formats.find(96).?;

    try std.testing.expect(vp8.offers_nack);
    try std.testing.expect(vp8.offers_nack_pli);

    // The audio section offered only transport-cc, which zix does not implement.
    const audio = try sectionAt(browser_offer, 0);
    const opus = (try read(audio[0], audio[1])).formats.find(111).?;

    try std.testing.expect(!opus.offers_nack);
    try std.testing.expect(!opus.offers_nack_pli);
}

test "zix webrtc sdp: media offer read, a section without rtcp-mux is not carryable" {
    // zix has one socket. A peer that wants RTCP on a second port is asking for something no
    // layer here can provide, and the answer has to refuse the section rather than pretend.
    const no_mux: []const u8 =
        "v=0\r\n" ++
        "o=- 1 2 IN IP4 127.0.0.1\r\n" ++
        "s=-\r\n" ++
        "t=0 0\r\n" ++
        "m=audio 9 UDP/TLS/RTP/SAVPF 111\r\n" ++
        "a=mid:0\r\n" ++
        "a=rtpmap:111 opus/48000/2\r\n";

    const found = try sectionAt(no_mux, 0);
    const parsed = try read(found[0], found[1]);

    try std.testing.expect(!parsed.rtcp_mux);
    try std.testing.expect(!parsed.isCarryable());
}

test "zix webrtc sdp: media offer read, a section the peer already refused is read anyway" {
    // Reading it is what lets the answer carry a matching refusal in the right position.
    const refused: []const u8 =
        "v=0\r\n" ++
        "o=- 1 2 IN IP4 127.0.0.1\r\n" ++
        "s=-\r\n" ++
        "t=0 0\r\n" ++
        "m=audio 0 UDP/TLS/RTP/SAVPF 111\r\n" ++
        "a=mid:0\r\n" ++
        "a=rtcp-mux\r\n" ++
        "a=rtpmap:111 opus/48000/2\r\n";

    const found = try sectionAt(refused, 0);
    const parsed = try read(found[0], found[1]);

    try std.testing.expect(parsed.rejected);
    try std.testing.expect(!parsed.isCarryable());
    try std.testing.expectEqualStrings("0", parsed.mid.?);
}

test "zix webrtc sdp: media offer read, a section of retransmission only is not carryable" {
    const rtx_only: []const u8 =
        "v=0\r\n" ++
        "o=- 1 2 IN IP4 127.0.0.1\r\n" ++
        "s=-\r\n" ++
        "t=0 0\r\n" ++
        "m=video 9 UDP/TLS/RTP/SAVPF 97\r\n" ++
        "a=mid:1\r\n" ++
        "a=rtcp-mux\r\n" ++
        "a=rtpmap:97 rtx/90000\r\n";

    const found = try sectionAt(rtx_only, 0);
    const parsed = try read(found[0], found[1]);

    try std.testing.expect(parsed.rtcp_mux);
    try std.testing.expect(!parsed.rejected);
    try std.testing.expect(!parsed.isCarryable());
}

test "zix webrtc sdp: media offer read, the session level direction reaches a silent section" {
    const session_level: []const u8 =
        "v=0\r\n" ++
        "o=- 1 2 IN IP4 127.0.0.1\r\n" ++
        "s=-\r\n" ++
        "t=0 0\r\n" ++
        "a=recvonly\r\n" ++
        "m=audio 9 UDP/TLS/RTP/SAVPF 111\r\n" ++
        "a=mid:0\r\n" ++
        "a=rtcp-mux\r\n" ++
        "a=rtpmap:111 opus/48000/2\r\n";

    const found = try sectionAt(session_level, 0);

    try std.testing.expectEqual(
        direction.Direction.RECVONLY,
        (try read(found[0], found[1])).direction,
    );
}

test "zix webrtc sdp: media offer isMediaSection, only the secure rtp shapes count" {
    const description = try session.parse(browser_offer);

    try std.testing.expect(isMediaSection(description.section(0).?));
    try std.testing.expect(isMediaSection(description.section(1).?));

    const data_channel: []const u8 =
        "v=0\r\n" ++
        "o=- 1 2 IN IP4 127.0.0.1\r\n" ++
        "s=-\r\n" ++
        "t=0 0\r\n" ++
        "m=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\n" ++
        "a=sctp-port:5000\r\n";

    const other = try session.parse(data_channel);
    try std.testing.expect(!isMediaSection(other.section(0).?));
}

test "zix webrtc sdp: media offer isMediaSection, a malformed media line is not one" {
    const broken: []const u8 =
        "v=0\r\n" ++
        "o=- 1 2 IN IP4 127.0.0.1\r\n" ++
        "s=-\r\n" ++
        "t=0 0\r\n" ++
        "m=audio\r\n";

    const description = try session.parse(broken);
    try std.testing.expect(!isMediaSection(description.section(0).?));
}

test "zix webrtc sdp: media offer read, a format list that is not payload types is refused" {
    const wrong: []const u8 =
        "v=0\r\n" ++
        "o=- 1 2 IN IP4 127.0.0.1\r\n" ++
        "s=-\r\n" ++
        "t=0 0\r\n" ++
        "m=audio 9 UDP/TLS/RTP/SAVPF opus\r\n" ++
        "a=rtcp-mux\r\n";

    const found = try sectionAt(wrong, 0);

    try std.testing.expectError(
        error.ZixWebrtc_SdpMediaOffer_BadPayloadType,
        read(found[0], found[1]),
    );
}

test "zix webrtc sdp: media offer read, a section with no mid still reads" {
    // RFC 8843 wants one, and an offer without BUNDLE is under no obligation to carry it.
    const no_mid: []const u8 =
        "v=0\r\n" ++
        "o=- 1 2 IN IP4 127.0.0.1\r\n" ++
        "s=-\r\n" ++
        "t=0 0\r\n" ++
        "m=audio 9 UDP/TLS/RTP/SAVPF 111\r\n" ++
        "a=rtcp-mux\r\n" ++
        "a=rtpmap:111 opus/48000/2\r\n";

    const found = try sectionAt(no_mid, 0);
    const parsed = try read(found[0], found[1]);

    try std.testing.expect(parsed.mid == null);
    try std.testing.expect(parsed.isCarryable());
}

