//! ZIX Http3 quic serverhello
//!
//! ### file: src/zix/udp/http3/quic/serverhello.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Builds the server Initial packet (RFC 9001 4, RFC 8446 4.1.3): X25519 ECDHE, a
//! ServerHello from tlz in a CRYPTO frame, sealed with the server Initial keys.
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
const protection = @import("protection.zig");
const keyschedule = @import("keyschedule.zig");
const varint = @import("varint.zig");
const AesKeys = @import("AesKeys.zig");

// --------------------------------------------------------- //
// Private:

const X25519 = std.crypto.dh.X25519;

/// A CRYPTO frame header: the type, the offset 0, and the length.
const CRYPTO_HEADER_MAX: usize = 1 + 1 + 2;

// --------------------------------------------------------- //
// Public:

/// Room for the CRYPTO frame of any ServerHello.
pub const SERVER_HELLO_MAX: usize = 640;

/// The CRYPTO frame of a ServerHello and its handshake state.
pub const ServerHello = @import("ServerHello.zig");

/// The built server Initial packet and its handshake state.
pub const ServerInitial = @import("ServerInitial.zig");

/// Build the CRYPTO frame of a ServerHello (RFC 9001 4, RFC 8446 4.1.3) and the
/// Handshake keys that follow from it.
///
/// Note:
/// - X25519 only. Without an X25519 share, or when negotiation does not give a
///   ServerHello (HelloRetryRequest, alert), the result is null.
///
/// Param:
/// out - []u8 (receives the CRYPTO frame)
/// hello - *const tlz.handshake.ClientHello (the parsed ClientHello)
/// client_hello_bytes - []const u8 (the raw ClientHello, fed to the transcript)
/// server_random - [32]u8 (fresh per connection)
/// ephemeral_secret - [32]u8 (our fresh X25519 private scalar)
///
/// Return:
/// - ?ServerHello (the frame plus the handshake state, null when not applicable)
pub fn buildServerHello(
    out: []u8,
    hello: *const tlz.handshake.ClientHello,
    client_hello_bytes: []const u8,
    server_random: [32]u8,
    ephemeral_secret: [32]u8,
) ?ServerHello {
    const client_share = hello.x25519_share orelse return null;
    if (client_share.len != 32) return null;

    const server_public = X25519.recoverPublicKey(ephemeral_secret);
    const client_public = client_share[0..32].*;
    const shared = X25519.scalarmult(ephemeral_secret, client_public) catch |err| switch (err) {
        error.IdentityElement => return null,
    };

    const params = switch (tlz.handshake.negotiate(hello, &server_public, &.{.X25519})) {
        .server_hello => |picked| picked,
        .hello_retry_request, .legacy_version, .alert => return null,
    };

    var sh_buf: [512]u8 = undefined;
    const server_hello = tlz.handshake.serializeServerHello(&sh_buf, &server_random, "", params);

    if (out.len < CRYPTO_HEADER_MAX + server_hello.len) return null;

    out[0] = 0x06;
    var pos: usize = 1;
    pos += varint.write(out[pos..], 0);
    pos += varint.write(out[pos..], server_hello.len);
    @memcpy(out[pos..][0..server_hello.len], server_hello);
    pos += server_hello.len;

    var transcript = tlz.key_schedule.Transcript.init();
    transcript.update(client_hello_bytes);
    transcript.update(server_hello);

    return .{
        .frames = out[0..pos],
        .shared = shared,
        .keys = keyschedule.handshakeKeys(shared, transcript.current()),
        .transcript = transcript,
    };
}

/// Build the server Initial packet carrying a ServerHello (RFC 9001 4, RFC 8446 4.1.3).
///
/// Note:
/// - X25519 only. Without an X25519 share, or when negotiation does not give a
///   ServerHello (HelloRetryRequest, alert), the result is null.
///
/// Param:
/// out - []u8 (receives the whole Initial packet)
/// hello - *const tlz.handshake.ClientHello (the parsed ClientHello)
/// client_hello_bytes - []const u8 (the raw ClientHello, fed to the transcript)
/// server_keys - AesKeys (the server Initial keys)
/// dcid - []const u8 (the client's SCID, our reply DCID)
/// scid - []const u8 (our SCID)
/// server_random - [32]u8 (fresh per connection)
/// ephemeral_secret - [32]u8 (our fresh X25519 private scalar)
///
/// Return:
/// - ?ServerInitial (the packet plus the handshake state, null when not applicable)
pub fn buildServerHelloInitial(
    out: []u8,
    hello: *const tlz.handshake.ClientHello,
    client_hello_bytes: []const u8,
    server_keys: AesKeys,
    dcid: []const u8,
    scid: []const u8,
    server_random: [32]u8,
    ephemeral_secret: [32]u8,
) ?ServerInitial {
    var frame_buf: [SERVER_HELLO_MAX]u8 = undefined;
    const built = buildServerHello(
        &frame_buf,
        hello,
        client_hello_bytes,
        server_random,
        ephemeral_secret,
    ) orelse return null;

    const sealed = protection.sealInitial(out, server_keys, dcid, scid, 0, built.frames);
    const packet = sealed catch |err| switch (err) {
        error.ZixHttp3_Protection_Truncated,
        error.ZixHttp3_Protection_WrongHeaderForm,
        error.ZixHttp3_Protection_FixedBitZero,
        error.ZixHttp3_Protection_ConnectionIdTooLong,
        error.ZixHttp3_Protection_NotInitial,
        error.ZixHttp3_Protection_NotHandshake,
        error.ZixHttp3_Protection_NotShort,
        error.ZixHttp3_Protection_HeaderTooLong,
        error.ZixHttp3_Protection_Decrypt,
        => return null,
    };

    return .{
        .packet = packet,
        .shared = built.shared,
        .keys = built.keys,
        .transcript = built.transcript,
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const crypto = @import("crypto.zig");
const frame = @import("frame.zig");

/// A minimal TLS 1.3 ClientHello: TLS_AES_128_GCM_SHA256, X25519, ed25519 and
/// ecdsa_secp256r1_sha256, one X25519 key share.
fn testClientHello(out: []u8, client_public: [32]u8) []const u8 {
    const head = [_]u8{ 0x01, 0x00, 0x00, 0x00, 0x03, 0x03 };
    const after_random = [_]u8{ 0x00, 0x00, 0x02, 0x13, 0x01, 0x01, 0x00 };
    const versions = [_]u8{ 0x00, 0x2b, 0x00, 0x03, 0x02, 0x03, 0x04 };
    const groups = [_]u8{ 0x00, 0x0a, 0x00, 0x04, 0x00, 0x02, 0x00, 0x1d };
    const signatures = [_]u8{ 0x00, 0x0d, 0x00, 0x06, 0x00, 0x04, 0x08, 0x07, 0x04, 0x03 };
    const key_share = [_]u8{ 0x00, 0x33, 0x00, 0x26, 0x00, 0x24, 0x00, 0x1d, 0x00, 0x20 };
    const extensions = versions ++ groups ++ signatures ++ key_share;

    var len: usize = 0;
    @memcpy(out[len..][0..head.len], &head);
    len += head.len;
    @memset(out[len..][0..32], 0x11);
    len += 32;
    @memcpy(out[len..][0..after_random.len], &after_random);
    len += after_random.len;
    std.mem.writeInt(u16, out[len..][0..2], extensions.len + 32, .big);
    len += 2;
    @memcpy(out[len..][0..extensions.len], &extensions);
    len += extensions.len;
    @memcpy(out[len..][0..32], &client_public);
    len += 32;

    const body = len - 4;
    out[1] = @truncate(body >> 16);
    out[2] = @truncate(body >> 8);
    out[3] = @truncate(body);

    return out[0..len];
}

fn testParsedHello(buf: []u8, client_secret: [32]u8) !tlz.handshake.ClientHello {
    const bytes = testClientHello(buf, X25519.recoverPublicKey(client_secret));

    return switch (tlz.handshake.parseClientHello(bytes)) {
        .ok => |parsed| parsed,
        .alert => error.TestUnexpectedResult,
    };
}

fn testBuild(
    out: []u8,
    hello: *const tlz.handshake.ClientHello,
    bytes: []const u8,
) ?ServerInitial {
    const keys = AesKeys.fromSecret(crypto.initialSecrets("abcdefgh").server);

    return buildServerHelloInitial(
        out,
        hello,
        bytes,
        keys,
        "client01",
        "server01",
        @splat(0x22),
        @splat(0x33),
    );
}

fn testInitial(out: []u8, hello_buf: []u8, client_secret: [32]u8) !?ServerInitial {
    const hello = try testParsedHello(hello_buf, client_secret);
    const bytes = testClientHello(hello_buf, X25519.recoverPublicKey(client_secret));

    return testBuild(out, &hello, bytes);
}

test "zix http3 quic: serverhello, the packet opens to a CRYPTO ServerHello" {
    var out: [1500]u8 = undefined;
    var hello_buf: [256]u8 = undefined;
    const initial = (try testInitial(&out, &hello_buf, @splat(0x44))).?;

    var plain: [1500]u8 = undefined;
    const keys = AesKeys.fromSecret(crypto.initialSecrets("abcdefgh").server);
    const opened = try protection.openInitial(initial.packet, keys, &plain);

    const parsed = try frame.parseFrame(opened.payload);

    try std.testing.expectEqual(@as(u64, 0), opened.packet_number);
    try std.testing.expectEqual(@as(u64, 0), parsed.frame.crypto.offset);
    try std.testing.expectEqual(@as(u8, 0x02), parsed.frame.crypto.data[0]);
}

test "zix http3 quic: serverhello, both sides reach the same shared secret" {
    var out: [1500]u8 = undefined;
    var hello_buf: [256]u8 = undefined;
    const client_secret: [32]u8 = @splat(0x44);
    const initial = (try testInitial(&out, &hello_buf, client_secret)).?;

    const server_public = X25519.recoverPublicKey(@splat(0x33));
    const client_shared = try X25519.scalarmult(client_secret, server_public);

    try std.testing.expectEqualSlices(u8, &client_shared, &initial.shared);
}

test "zix http3 quic: serverhello, the keys follow the CH and SH transcript" {
    var out: [1500]u8 = undefined;
    var hello_buf: [256]u8 = undefined;
    const initial = (try testInitial(&out, &hello_buf, @splat(0x44))).?;
    const keys = keyschedule.handshakeKeys(initial.shared, initial.transcript.current());

    try std.testing.expectEqualSlices(u8, &keys.server_traffic, &initial.keys.server_traffic);
    try std.testing.expectEqualSlices(u8, &keys.client.key, &initial.keys.client.key);
}

test "zix http3 quic: serverhello, a hello without an X25519 share is null" {
    var out: [1500]u8 = undefined;
    var hello_buf: [256]u8 = undefined;
    var hello = try testParsedHello(&hello_buf, @splat(0x44));
    hello.x25519_share = null;

    try std.testing.expect(testBuild(&out, &hello, "") == null);
}

test "zix http3 quic: serverhello, a short X25519 share is null" {
    var out: [1500]u8 = undefined;
    var hello_buf: [256]u8 = undefined;
    var hello = try testParsedHello(&hello_buf, @splat(0x44));
    hello.x25519_share = "short";

    try std.testing.expect(testBuild(&out, &hello, "") == null);
}

test "zix http3 quic: serverhello, an all-zero client share is null" {
    var out: [1500]u8 = undefined;
    var hello_buf: [256]u8 = undefined;
    var hello = try testParsedHello(&hello_buf, @splat(0x44));
    const zero: [32]u8 = @splat(0);
    hello.x25519_share = &zero;

    try std.testing.expect(testBuild(&out, &hello, "") == null);
}

test "zix http3 quic: serverhello, a small output buffer is null" {
    var out: [40]u8 = undefined;
    var hello_buf: [256]u8 = undefined;

    try std.testing.expect((try testInitial(&out, &hello_buf, @splat(0x44))) == null);
}

test "zix http3 quic: serverhello, buildServerHello gives the frame the Initial carries" {
    var out: [1500]u8 = undefined;
    var hello_buf: [256]u8 = undefined;
    const initial = (try testInitial(&out, &hello_buf, @splat(0x44))).?;
    const keys = AesKeys.fromSecret(crypto.initialSecrets("abcdefgh").server);
    var plain: [1500]u8 = undefined;
    const opened = try protection.openInitial(initial.packet, keys, &plain);

    const hello = try testParsedHello(&hello_buf, @splat(0x44));
    const bytes = testClientHello(&hello_buf, X25519.recoverPublicKey(@splat(0x44)));
    var frame_buf: [SERVER_HELLO_MAX]u8 = undefined;
    const built = buildServerHello(&frame_buf, &hello, bytes, @splat(0x22), @splat(0x33)).?;

    try std.testing.expectEqualSlices(u8, opened.payload, built.frames);
    try std.testing.expectEqualSlices(u8, &initial.shared, &built.shared);
}

test "zix http3 quic: serverhello, buildServerHello into a small buffer is null" {
    var hello_buf: [256]u8 = undefined;
    const hello = try testParsedHello(&hello_buf, @splat(0x44));
    var frame_buf: [40]u8 = undefined;

    try std.testing.expect(
        buildServerHello(&frame_buf, &hello, "", @splat(0x22), @splat(0x33)) == null,
    );
}

