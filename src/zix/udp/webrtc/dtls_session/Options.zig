//! ZIX Webrtc dtls session Options
//!
//! ### file: src/zix/udp/webrtc/dtls_session/Options.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What the server brings to every handshake it answers.
//!
//! ### note:
//!
//! - `server_random` and `server_eph_secret` are per handshake and never reused, so they are
//!   taken from the caller rather than drawn here. That also lets a test pin them.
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
const dtls_connection = @import("tlz").Dtls.Server;
const dtls_cookie = @import("tlz").Dtls.cookie;
const dtls_exporter = @import("tlz").Dtls.exporter;
const dtls_flight = @import("tlz").Dtls.flight;

const EcdsaP256 = std.crypto.sign.ecdsa.EcdsaP256Sha256;

// --------------------------------------------------------- //
// Fields:

/// Borrowed, and must outlive the session.
certificate_der: []const u8,
signing_key: EcdsaP256.KeyPair,
cookie_secret: [dtls_cookie.SECRET_LEN]u8,
server_random: [32]u8,
server_eph_secret: [32]u8,
/// Largest handshake fragment body this server emits.
max_fragment_len: usize = dtls_connection.DEFAULT_MAX_FRAGMENT,
/// Largest datagram a flight piece may fill.
path_max_bytes: usize = 1200,
/// How many times one flight goes out again before the session gives up.
max_retransmits: usize = dtls_flight.DEFAULT_MAX_RETRANSMITS,
/// SRTP profiles this peer will carry media under, best first (RFC 5764 4.1). Empty is the
/// data-channel-only server: use_srtp is left unanswered and no media keys are exported.
srtp_profiles: []const dtls_exporter.SrtpProfile = &.{},

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testOptions() !Self {
    const secret_key = try EcdsaP256.SecretKey.fromBytes(@splat(0x11));

    return .{
        .certificate_der = "",
        .signing_key = try EcdsaP256.KeyPair.fromSecretKey(secret_key),
        .cookie_secret = @splat(1),
        .server_random = @splat(2),
        .server_eph_secret = @splat(3),
    };
}

test "zix webrtc: dtls Options, a fragment fits the path by default" {
    const options = try testOptions();

    try std.testing.expect(options.max_fragment_len < options.path_max_bytes);
}

test "zix webrtc: dtls Options, no srtp profile is offered by default" {
    const options = try testOptions();

    try std.testing.expectEqual(@as(usize, 0), options.srtp_profiles.len);
    try std.testing.expect(options.max_retransmits > 0);
}

