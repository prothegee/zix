//! ZIX Webrtc connection Options
//!
//! ### file: src/zix/udp/webrtc/connection/Options.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What one connection is built with. Assembled by the engine from its config.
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
const dtls_exporter = @import("tlz").Dtls.exporter;

const EcdsaP256 = std.crypto.sign.ecdsa.EcdsaP256Sha256;

// --------------------------------------------------------- //
// Fields:

/// This agent's ICE credentials, the pair every check is verified against. Borrowed.
ice_ufrag: []const u8,
ice_password: []const u8,
/// The peer's ufrag, the second half of the USERNAME its checks carry. Borrowed. Null takes
/// whatever the peer calls itself, which is what a peer that draws its own ufrag needs.
peer_ice_ufrag: ?[]const u8,
/// The certificate this server presents, DER encoded. Borrowed.
certificate_der: []const u8,
signing_key: EcdsaP256.KeyPair,
max_handshake_fragment: usize = 1024,
/// The SRTP profiles this endpoint offers in the use_srtp extension, best first. Borrowed.
/// Empty answers no media: the handshake exports no keys, and RTP from the peer is dropped
/// where it is routed, which is what a data-channel-only server wants.
srtp_profiles: []const dtls_exporter.SrtpProfile = &.{},
/// Largest datagram this connection sends.
path_max_bytes: usize = 1200,
/// Largest datagram this connection is handed.
max_datagram_bytes: usize = 1500,
outbound_streams: u16 = 128,
inbound_streams: u16 = 128,
max_channels: usize = 64,
/// How long the peer may say nothing before the connection is dropped.
peer_idle_ms: u32 = 30000,
/// How long after the last authenticated check consent lapses (RFC 7675 5.1).
consent_timeout_ms: u32 = 30000,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testOptions() !Self {
    const secret_key = try EcdsaP256.SecretKey.fromBytes(@splat(0x11));

    return .{
        .ice_ufrag = "zixL",
        .ice_password = "zixlocalpasswordaaaaaa",
        .peer_ice_ufrag = null,
        .certificate_der = "",
        .signing_key = try EcdsaP256.KeyPair.fromSecretKey(secret_key),
    };
}

test "zix webrtc: Options, a data channel server offers no srtp profile" {
    const options = try testOptions();

    try std.testing.expectEqual(@as(usize, 0), options.srtp_profiles.len);
    try std.testing.expect(options.peer_ice_ufrag == null);
}

test "zix webrtc: Options, a full dtls record fits the datagram it is handed" {
    const connection = @import("../connection.zig");
    const options = try testOptions();

    try std.testing.expect(
        options.path_max_bytes + connection.DTLS_OVERHEAD <= options.max_datagram_bytes,
    );
}

test "zix webrtc: Options, consent lasts as long as the idle limit" {
    const options = try testOptions();

    try std.testing.expectEqual(options.peer_idle_ms, options.consent_timeout_ms);
}

