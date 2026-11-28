//! ZIX Http3 quic keyschedule
//!
//! ### file: src/zix/udp/http3/quic/keyschedule.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The QUIC handshake key schedule: the TLS 1.3 secret tree from tlz (RFC 8446 7.1)
//! feeding the QUIC key labels (RFC 9001 5.1) for the Handshake and 1-RTT levels.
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
const tlz = @import("tlz");
const crypto = @import("crypto.zig");
const AesKeys = @import("AesKeys.zig");

// --------------------------------------------------------- //
// Private:

const ks = tlz.key_schedule;

// --------------------------------------------------------- //
// Public:

/// The Handshake level keys and secrets.
pub const HandshakeKeys = @import("HandshakeKeys.zig");

/// The 1-RTT application keys.
pub const AppKeys = @import("AppKeys.zig");

/// Derive the Handshake level keys (RFC 8446 7.1, RFC 9001 5).
///
/// Param:
/// shared - [32]u8 (the ECDHE shared secret)
/// transcript_hash - crypto.Secret (SHA-256 of ClientHello then ServerHello)
///
/// Return:
/// - HandshakeKeys (both directions plus the secrets)
pub fn handshakeKeys(shared: [32]u8, transcript_hash: crypto.Secret) HandshakeKeys {
    const zero: crypto.Secret = @splat(0);
    const empty_hash = ks.Transcript.init().current();
    const early = ks.HkdfSha256.extract(&zero, &zero);
    const derived = ks.deriveSecret(early, "derived", empty_hash);
    const handshake_secret = ks.HkdfSha256.extract(&derived, &shared);

    const server_traffic = ks.deriveSecret(handshake_secret, "s hs traffic", transcript_hash);
    const client_traffic = ks.deriveSecret(handshake_secret, "c hs traffic", transcript_hash);

    return .{
        .server = AesKeys.fromSecret(server_traffic),
        .client = AesKeys.fromSecret(client_traffic),
        .handshake_secret = handshake_secret,
        .server_traffic = server_traffic,
        .client_traffic = client_traffic,
    };
}

/// Derive the 1-RTT application keys (RFC 8446 7.1, RFC 9001 5).
///
/// Param:
/// handshake_secret - crypto.Secret (from `handshakeKeys`)
/// transcript_through_finished - crypto.Secret (SHA-256 through the server Finished)
///
/// Return:
/// - AppKeys (both directions)
pub fn applicationKeys(
    handshake_secret: crypto.Secret,
    transcript_through_finished: crypto.Secret,
) AppKeys {
    const zero: crypto.Secret = @splat(0);
    const empty_hash = ks.Transcript.init().current();
    const derived_master = ks.deriveSecret(handshake_secret, "derived", empty_hash);
    const master = ks.HkdfSha256.extract(&derived_master, &zero);

    const server_ap = ks.deriveSecret(master, "s ap traffic", transcript_through_finished);
    const client_ap = ks.deriveSecret(master, "c ap traffic", transcript_through_finished);

    return .{
        .server = AesKeys.fromSecret(server_ap),
        .client = AesKeys.fromSecret(client_ap),
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testHex(comptime text: []const u8) [text.len / 2]u8 {
    const bytes = comptime blk: {
        var buf: [text.len / 2]u8 = undefined;
        _ = std.fmt.hexToBytes(&buf, text) catch |err| switch (err) {
            error.InvalidCharacter,
            error.InvalidLength,
            error.NoSpaceLeft,
            => @compileError("malformed test hex"),
        };

        break :blk buf;
    };

    return bytes;
}

test "zix http3 quic: keyschedule, handshakeKeys follows the RFC 8448 trace" {
    const shared = testHex("8bd4054fb55b9d63fdfbacf9f04b9f0d35e6d63f537563efd46272900f89492d");
    const hash = testHex("860c06edc07858ee8e78f0e7428c58edd6b43f2ca3e6e95f02ed063cf0e1cad8");
    const keys = handshakeKeys(shared, hash);

    const secret = testHex("1dc826e93606aa6fdc0aadc12f741b01046aa6b99f691ed221a9f0ca043fbeac");
    const server = testHex("b67b7d690cc16c4e75e54213cb2d37b4e9c912bcded9105d42befd59d391ad38");
    const client = testHex("b3eddb126e067f35a780b3abf45e2d8f3b1a950738f52e9600746a0e27a55a21");
    try std.testing.expectEqualSlices(u8, &secret, &keys.handshake_secret);
    try std.testing.expectEqualSlices(u8, &server, &keys.server_traffic);
    try std.testing.expectEqualSlices(u8, &client, &keys.client_traffic);
}

test "zix http3 quic: keyschedule, handshakeKeys is deterministic" {
    const shared: [32]u8 = @splat(0x2b);
    const transcript: crypto.Secret = @splat(0x39);
    const first = handshakeKeys(shared, transcript);
    const second = handshakeKeys(shared, transcript);

    try std.testing.expectEqualSlices(u8, &first.server.key, &second.server.key);
    try std.testing.expectEqualSlices(u8, &first.client.iv, &second.client.iv);
}

test "zix http3 quic: keyschedule, handshakeKeys splits the directions" {
    const keys = handshakeKeys(@splat(0x2b), @splat(0x39));

    try std.testing.expect(!std.mem.eql(u8, &keys.server.key, &keys.client.key));
    try std.testing.expect(!std.mem.eql(u8, &keys.server_traffic, &keys.client_traffic));
}

test "zix http3 quic: keyschedule, another transcript gives other keys" {
    const first = handshakeKeys(@splat(0x2b), @splat(0x39));
    const second = handshakeKeys(@splat(0x2b), @splat(0x40));

    try std.testing.expect(!std.mem.eql(u8, &first.server.key, &second.server.key));
}

test "zix http3 quic: keyschedule, applicationKeys splits the directions" {
    const handshake = handshakeKeys(@splat(0x2b), @splat(0x39));
    const app = applicationKeys(handshake.handshake_secret, @splat(0x41));

    try std.testing.expect(!std.mem.eql(u8, &app.server.key, &app.client.key));
    try std.testing.expect(!std.mem.eql(u8, &app.server.key, &handshake.server.key));
}

