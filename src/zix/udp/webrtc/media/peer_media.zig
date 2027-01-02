//! ZIX Webrtc media peer media
//!
//! ### file: src/zix/udp/webrtc/media/peer_media.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Media state of one WebRTC peer (RFC 5764 4.2, RFC 7667 3.7).
//!
//! ### note:
//!
//! - zix always answers the handshake, so the peer is always the DTLS client. That fixes which
//!   half of the exported keys is which: the client write key opens what arrives, the server
//!   write key seals what leaves. Swapping them authenticates nothing and looks exactly like a
//!   peer sending garbage.
//! - A packet is opened ONCE and sealed once per receiver. Opening it a second time is a replay
//!   of an index the source stream has already accepted, so a room is served by one `open` on
//!   the sender and one `sealFor` on each member.
//! - Nothing here reads the payload. Between opening and sealing the bytes are copied and
//!   nothing else, which is what lets a forwarder carry a codec it has never heard of.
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
const forward = @import("forward.zig");
const route = @import("route.zig");
const srtcp = @import("srtcp.zig");
const stream_set = @import("stream_set.zig");

// --------------------------------------------------------- //
// Public:

/// One opened packet, and the header it arrived with.
pub const Opened = @import("peer_media/Opened.zig");

/// One peer's media, both ways.
pub const PeerMedia = @import("peer_media/PeerMedia.zig");

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const dtls_exporter = @import("tlz").Dtls.exporter;

const TEST_KEYS: dtls_exporter.SrtpKeys = .{
    .client_write_key = @splat(1),
    .server_write_key = @splat(2),
    .client_write_salt = @splat(3),
    .server_write_salt = @splat(4),
};

test "zix webrtc media: peer media, an encrypting profile builds both directions" {
    _ = try PeerMedia.init(.SRTP_AES128_CM_HMAC_SHA1_80, TEST_KEYS);
    _ = try PeerMedia.init(.SRTP_AES128_CM_HMAC_SHA1_32, TEST_KEYS);
}

test "zix webrtc media: peer media, a null profile is refused" {
    try std.testing.expectError(
        error.ZixWebrtc_MediaPeerMedia_UnsupportedProfile,
        PeerMedia.init(.SRTP_NULL_HMAC_SHA1_80, TEST_KEYS),
    );
}

