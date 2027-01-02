//! ZIX Webrtc sdp answer Config
//!
//! ### file: src/zix/udp/webrtc/sdp/answer/Config.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What this endpoint answers with.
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
const answer = @import("../answer.zig");
const attribute = @import("../attribute.zig");
const candidate = @import("../candidate.zig");
const fingerprint_mod = @import("../fingerprint.zig");
const ice = @import("../../ice/candidate.zig");
const line = @import("../line.zig");
const offer = @import("../offer.zig");
const session_mod = @import("../session.zig");
const setup = @import("../setup.zig");

const IpAddress = std.Io.net.IpAddress;

// --------------------------------------------------------- //
// Fields:

/// This endpoint's ICE username fragment.
ice_ufrag: []const u8,
/// This endpoint's ICE password, which is the key connectivity checks are signed with.
ice_pwd: []const u8,
/// The hash of the certificate this endpoint will present in the DTLS handshake.
fingerprint: fingerprint_mod.Fingerprint,
/// Where this endpoint listens, which becomes the connection line and the one candidate.
address: IpAddress,
/// The SCTP port inside the association.
sctp_port: u16 = answer.DEFAULT_SCTP_PORT,
/// The largest message this endpoint will take, or zero for any size.
max_message_size: u32 = answer.DEFAULT_MAX_MESSAGE_SIZE,
/// Unique per session (RFC 8829 5.2.1), drawn by the caller. Keep it at or below
/// MAX_SESSION_ID: a browser reads this field into a signed 64-bit integer and refuses the
/// whole answer if it does not fit.
session_id: u64,
/// This endpoint's identifier for the DTLS association, sent only when the offer had one.
tls_id: ?[]const u8 = null,
/// Whether to carry offered audio and video. Off by default, which answers a media section
/// with a proper refusal rather than pretending zix will relay it.
carry_media: bool = false,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const browser_offer: []const u8 =
    "v=0\r\n" ++
    "o=- 4611731400430051336 2 IN IP4 127.0.0.1\r\n" ++
    "s=-\r\n" ++
    "t=0 0\r\n" ++
    "a=group:BUNDLE 0\r\n" ++
    "a=msid-semantic: WMS\r\n" ++
    "m=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\n" ++
    "c=IN IP4 0.0.0.0\r\n" ++
    "a=ice-ufrag:4ZcD\r\n" ++
    "a=ice-pwd:2/1muCWoOi3uLifh0NuRHlZ6\r\n" ++
    "a=ice-options:trickle\r\n" ++
    "a=fingerprint:sha-256 6B:8B:F0:65:5F:78:E2:51:3B:AC:6F:F3:3F:46:1B:35:" ++
    "DC:B8:5F:64:1A:24:C2:43:F0:A1:58:D0:A1:2C:19:08\r\n" ++
    "a=setup:actpass\r\n" ++
    "a=mid:0\r\n" ++
    "a=sctp-port:5000\r\n" ++
    "a=max-message-size:262144\r\n";

const listen_address: IpAddress = .{ .ip4 = .{
    .bytes = .{ 203, 0, 113, 200 },
    .port = 9091,
} };

fn testConfig() Self {
    return .{
        .ice_ufrag = "zixA",
        .ice_pwd = "zixPasswordThatIsLongEnough",
        .fingerprint = fingerprint_mod.compute("a certificate", .SHA_256),
        .address = listen_address,
        .session_id = 4_611_731_400_430_051_337,
    };
}

/// Build the answer to the browser offer, for the tests below.
fn answerText(out: []u8) ![]const u8 {
    const parsed = try offer.read(browser_offer);

    return (try answer.write(out, parsed, testConfig())).text;
}

test "zix webrtc sdp: answer write, the result is a description that parses" {
    var out: [answer.MAX_ANSWER_BYTES]u8 = undefined;
    const text = try answerText(&out);
    const parsed = try session_mod.parse(text);

    try std.testing.expectEqual(@as(usize, 1), parsed.sectionCount());
    try std.testing.expect(parsed.dataChannelSection() != null);
}

test "zix webrtc sdp: answer write, the first four lines are the ones JSEP requires" {
    var out: [answer.MAX_ANSWER_BYTES]u8 = undefined;
    const text = try answerText(&out);

    try std.testing.expect(
        std.mem.startsWith(
            u8,
            text,
            "v=0\r\no=- 4611731400430051337 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\n",
        ),
    );
}

test "zix webrtc sdp: answer write, the origin line does not carry the real address" {
    var out: [answer.MAX_ANSWER_BYTES]u8 = undefined;
    const text = try answerText(&out);
    const parsed = try session_mod.parse(text);
    const origin = line.find(parsed.session, .ORIGIN) orelse return error.TestUnexpectedResult;

    // RFC 8828: the address in this field is read by nobody and leaks a local address.
    try std.testing.expect(std.mem.indexOf(u8, origin.value, "203.0.113.200") == null);
    try std.testing.expect(std.mem.endsWith(u8, origin.value, answer.ORIGIN_ADDRESS));
}

test "zix webrtc sdp: answer write, the media section keeps the offered shape" {
    var out: [answer.MAX_ANSWER_BYTES]u8 = undefined;
    const text = try answerText(&out);
    const parsed = try session_mod.parse(text);
    const section = parsed.dataChannelSection() orelse return error.TestUnexpectedResult;
    const media_line = try section.mediaLine();

    try std.testing.expect(media_line.isDataChannel());
    try std.testing.expect(!media_line.isRejected());
    try std.testing.expectEqual(@as(u16, 9091), media_line.port);
}

test "zix webrtc sdp: answer write, the transport port and the SCTP port are different numbers" {
    var out: [answer.MAX_ANSWER_BYTES]u8 = undefined;
    const text = try answerText(&out);
    const parsed = try session_mod.parse(text);
    const section = parsed.dataChannelSection() orelse return error.TestUnexpectedResult;

    try std.testing.expectEqual(@as(u16, 9091), (try section.mediaLine()).port);
    try std.testing.expectEqualStrings("5000", attribute.findValue(section.text, "sctp-port").?);
}

test "zix webrtc sdp: answer write, the connection line carries the real address" {
    var out: [answer.MAX_ANSWER_BYTES]u8 = undefined;
    const text = try answerText(&out);
    const parsed = try session_mod.parse(text);
    const section = parsed.dataChannelSection() orelse return error.TestUnexpectedResult;
    const connection = line.find(
        section.text,
        .CONNECTION,
    ) orelse return error.TestUnexpectedResult;

    try std.testing.expectEqualStrings("IN IP4 203.0.113.200", connection.value);
}

test "zix webrtc sdp: answer write, an ice-lite agent says so and names its credentials" {
    var out: [answer.MAX_ANSWER_BYTES]u8 = undefined;
    const text = try answerText(&out);
    const parsed = try session_mod.parse(text);
    const section = parsed.dataChannelSection() orelse return error.TestUnexpectedResult;

    try std.testing.expect(attribute.has(parsed.session, "ice-lite"));
    try std.testing.expectEqualStrings("zixA", attribute.findValue(section.text, "ice-ufrag").?);
    try std.testing.expectEqualStrings(
        "zixPasswordThatIsLongEnough",
        attribute.findValue(section.text, "ice-pwd").?,
    );
    try std.testing.expectEqualStrings(
        "ice2",
        attribute.findValue(section.text, "ice-options").?,
    );
}

test "zix webrtc sdp: answer write, the fingerprint is this endpoint's own" {
    var out: [answer.MAX_ANSWER_BYTES]u8 = undefined;
    const text = try answerText(&out);
    const parsed = try session_mod.parse(text);
    const section = parsed.dataChannelSection() orelse return error.TestUnexpectedResult;

    const written = attribute.findValue(section.text, fingerprint_mod.ATTRIBUTE).?;
    const read_back = try fingerprint_mod.read(written);
    const own = fingerprint_mod.compute("a certificate", .SHA_256);

    try std.testing.expect(own.matches(&read_back));
}

test "zix webrtc sdp: answer write, the bundle group and mid are echoed back" {
    var out: [answer.MAX_ANSWER_BYTES]u8 = undefined;
    const text = try answerText(&out);
    const parsed = try session_mod.parse(text);
    const section = parsed.dataChannelSection() orelse return error.TestUnexpectedResult;

    try std.testing.expectEqualStrings(
        "BUNDLE 0",
        attribute.findValue(parsed.session, "group").?,
    );
    try std.testing.expectEqualStrings("0", attribute.findValue(section.text, "mid").?);
}

test "zix webrtc sdp: answer write, one host candidate goes out and the list is closed" {
    var out: [answer.MAX_ANSWER_BYTES]u8 = undefined;
    const text = try answerText(&out);
    const parsed = try session_mod.parse(text);
    const section = parsed.dataChannelSection() orelse return error.TestUnexpectedResult;

    const written = attribute.findValue(section.text, candidate.ATTRIBUTE).?;
    const entry = try candidate.read(written);

    try std.testing.expectEqualStrings("203.0.113.200", entry.address);
    try std.testing.expectEqual(@as(u16, 9091), entry.port);
    try std.testing.expectEqual(ice.Type.HOST, entry.kind);
    try std.testing.expect(attribute.has(section.text, candidate.END_OF_CANDIDATES));
}

test "zix webrtc sdp: answer write, the answer reads back as an offer would" {
    // The strongest check available without a peer: the answer this endpoint builds is itself a
    // description the reader accepts, with every field it was given.
    var out: [answer.MAX_ANSWER_BYTES]u8 = undefined;
    const text = try answerText(&out);
    const parsed = try offer.read(text);

    try std.testing.expectEqualStrings("zixA", parsed.ice_ufrag);
    try std.testing.expectEqualStrings("zixPasswordThatIsLongEnough", parsed.ice_pwd);
    try std.testing.expectEqual(setup.Role.PASSIVE, parsed.setup);
    try std.testing.expectEqual(@as(u16, 5000), parsed.sctp_port);
    try std.testing.expectEqual(answer.DEFAULT_MAX_MESSAGE_SIZE, parsed.max_message_size);
    try std.testing.expect(parsed.ice_lite);
    try std.testing.expect(parsed.ice2);
}

