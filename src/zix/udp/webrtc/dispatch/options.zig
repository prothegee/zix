//! ZIX Webrtc dispatch options
//!
//! ### file: src/zix/udp/webrtc/dispatch/options.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Turns the server config into what one peer and its buffers are built with.
//!
//! ### note:
//!
//! Every slice is borrowed from the config, so the config must outlive the server.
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
const ServerConfig = @import("../ServerConfig.zig");
const connection = @import("../connection.zig");
const srtp = @import("../media/srtp.zig");

const EcdsaP256 = std.crypto.sign.ecdsa.EcdsaP256Sha256;

// --------------------------------------------------------- //
// Private:

/// Room past the path size and the DTLS record for an outbound datagram.
const SEND_SLACK: usize = 64;

// --------------------------------------------------------- //
// Public:

/// The P-256 key pair of the TLS context.
///
/// Param:
/// config - ServerConfig
///
/// Return:
/// - ?EcdsaP256.KeyPair (null without a context, or when its key is another kind)
pub fn ecdsaKey(config: ServerConfig) ?EcdsaP256.KeyPair {
    const tls = config.tls orelse return null;

    return switch (tls.signing_key) {
        .ecdsa_p256 => |pair| pair,
        else => null,
    };
}

/// The options every peer of this server is opened with.
///
/// Param:
/// config - ServerConfig
///
/// Return:
/// - ?connection.Options (null when ecdsaKey has no key, run() refuses that config first)
pub fn fromConfig(config: ServerConfig) ?connection.Options {
    const tls = config.tls orelse return null;
    const signing_key = ecdsaKey(config) orelse return null;

    return .{
        .ice_ufrag = config.ice_ufrag,
        .ice_password = config.ice_password,
        .peer_ice_ufrag = if (config.accept_any_peer_ice_ufrag) null else config.peer_ice_ufrag,
        .certificate_der = tls.cert_der,
        .signing_key = signing_key,
        .max_handshake_fragment = config.max_handshake_fragment,
        .srtp_profiles = if (config.carry_media) ServerConfig.SRTP_PROFILES else &.{},
        .path_max_bytes = config.path_max_bytes,
        .max_datagram_bytes = config.max_recv_buf,
        .outbound_streams = config.outbound_streams,
        .inbound_streams = config.inbound_streams,
        .max_channels = config.max_channels,
        .peer_idle_ms = config.peer_idle_ms,
    };
}

/// Bytes the outbound scratch buffer needs for one datagram.
///
/// Note:
/// - A forwarded media packet can leave larger than it came in: the receiver's SRTP tag may be
///   longer than the sender's. The received size plus MAX_OVERHEAD covers that.
///
/// Param:
/// config - ServerConfig
///
/// Return:
/// - usize
pub fn sendBufBytes(config: ServerConfig) usize {
    const forwarded = config.max_recv_buf + srtp.MAX_OVERHEAD;
    const wrapped = config.path_max_bytes + connection.DTLS_OVERHEAD + SEND_SLACK;

    return @max(forwarded, wrapped);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const test_support = @import("test_support.zig");

test "zix webrtc dispatch: options, fromConfig carries the config through" {
    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, 9083);
    config.path_max_bytes = 1100;
    config.max_channels = 8;
    config.peer_idle_ms = 12_000;

    const options = fromConfig(config).?;

    try std.testing.expectEqualStrings(config.ice_ufrag, options.ice_ufrag);
    try std.testing.expectEqualStrings(config.peer_ice_ufrag, options.peer_ice_ufrag.?);
    try std.testing.expectEqual(@as(usize, 1100), options.path_max_bytes);
    try std.testing.expectEqual(@as(usize, 8), options.max_channels);
    try std.testing.expectEqual(@as(u32, 12_000), options.peer_idle_ms);
    try std.testing.expectEqual(config.max_recv_buf, options.max_datagram_bytes);
}

test "zix webrtc dispatch: options, media off offers no srtp profile" {
    var tls = try test_support.tlsContext();
    const options = fromConfig(test_support.serverConfig(&tls, 9083)).?;

    try std.testing.expectEqual(@as(usize, 0), options.srtp_profiles.len);
}

test "zix webrtc dispatch: options, carry_media offers the engine profiles" {
    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, 9083);
    config.carry_media = true;

    const options = fromConfig(config).?;

    try std.testing.expectEqual(ServerConfig.SRTP_PROFILES.len, options.srtp_profiles.len);
}

test "zix webrtc dispatch: options, any peer ufrag leaves the peer unnamed" {
    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, 9083);
    config.accept_any_peer_ice_ufrag = true;

    try std.testing.expect(fromConfig(config).?.peer_ice_ufrag == null);
}

test "zix webrtc dispatch: options, no tls context gives no options" {
    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, 9083);
    config.tls = null;

    try std.testing.expect(ecdsaKey(config) == null);
    try std.testing.expect(fromConfig(config) == null);
}

test "zix webrtc dispatch: options, an ed25519 key gives no options" {
    var tls = try test_support.tlsContext();
    tls.signing_key = .{
        .ed25519 = try std.crypto.sign.Ed25519.KeyPair.generateDeterministic(@splat(0x31)),
    };

    try std.testing.expect(fromConfig(test_support.serverConfig(&tls, 9083)) == null);
}

test "zix webrtc dispatch: options, sendBufBytes covers a resealed full datagram" {
    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, 9083);

    try std.testing.expectEqual(
        config.max_recv_buf + srtp.MAX_OVERHEAD,
        sendBufBytes(config),
    );

    // A path wider than the receive slot sets the size instead.
    config.path_max_bytes = 4096;

    try std.testing.expectEqual(
        4096 + connection.DTLS_OVERHEAD + SEND_SLACK,
        sendBufBytes(config),
    );
}

