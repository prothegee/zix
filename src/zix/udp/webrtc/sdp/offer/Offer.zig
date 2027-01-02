//! ZIX Webrtc sdp offer Offer
//!
//! ### file: src/zix/udp/webrtc/sdp/offer/Offer.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A data channel offer, read down to what an answer needs.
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
const fingerprint_mod = @import("../fingerprint.zig");
const media = @import("../media.zig");
const session = @import("../session.zig");
const setup_mod = @import("../setup.zig");

// --------------------------------------------------------- //
// Fields:

/// The whole description, borrowed.
text: []const u8,
/// The description cut into regions, so an answer can walk every section the offer had and
/// not just the data channel one (RFC 3264 6).
description: session.Description,
/// The data channel section, borrowed.
section: session.Section,
/// The section's `m=` line.
media_line: media.Media,
/// The peer's ICE username fragment.
ice_ufrag: []const u8,
/// The peer's ICE password, which is the key for connectivity checks.
ice_pwd: []const u8,
/// Whether the peer said it is an ice-lite agent, in which case neither side sends checks.
ice_lite: bool,
/// Whether the peer announced RFC 8445 support with an "ice2" option.
ice2: bool,
/// The certificate hash the DTLS handshake has to match.
fingerprint: fingerprint_mod.Fingerprint,
/// Who the peer says will start the DTLS handshake.
setup: setup_mod.Role,
/// The section's identification tag, which an answer echoes back.
mid: ?[]const u8,
/// The BUNDLE group as the peer wrote it, when there was one.
bundle: ?[]const u8,
/// The peer's identifier for the DTLS association, which the answer only carries if the
/// offer did (RFC 8842 5.3).
tls_id: ?[]const u8,
/// The SCTP port inside the association, which is not the transport port.
sctp_port: u16,
/// The largest message the peer will take, or zero for any size.
max_message_size: u32,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const offer_mod = @import("../offer.zig");

const TEST_DIGEST = "00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF:" ++
    "00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF";

const TEST_OFFER = "v=0\r\no=- 1 2 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\n" ++
    "m=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\n" ++
    "a=ice-ufrag:peer\r\na=ice-pwd:peerpasswordbbbbbbbbbb\r\n" ++
    "a=fingerprint:sha-256 " ++ TEST_DIGEST ++ "\r\n" ++
    "a=setup:actpass\r\na=sctp-port:5000\r\n";

test "zix webrtc sdp: Offer, borrows the credentials from the text" {
    const offer: Self = try offer_mod.read(TEST_OFFER);

    try std.testing.expectEqualStrings("peer", offer.ice_ufrag);
    try std.testing.expectEqualStrings("peerpasswordbbbbbbbbbb", offer.ice_pwd);
    try std.testing.expectEqual(@as(u16, 5000), offer.sctp_port);
}

test "zix webrtc sdp: Offer, optional parts that are absent are null" {
    const offer: Self = try offer_mod.read(TEST_OFFER);

    try std.testing.expect(offer.mid == null);
    try std.testing.expect(offer.bundle == null);
    try std.testing.expect(offer.tls_id == null);
    try std.testing.expect(!offer.ice_lite);
    try std.testing.expect(!offer.ice2);
}

