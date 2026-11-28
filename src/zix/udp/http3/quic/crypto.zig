//! ZIX Http3 quic crypto
//!
//! ### file: src/zix/udp/http3/quic/crypto.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! QUIC packet protection key material (RFC 9001 5, 6): Initial secrets, HKDF-
//! Expand-Label, the AEAD nonce, the header protection masks, the Retry tag, the
//! key update ratchet, and the AEAD usage limits.
//!
//! ### note:
//!
//! The live path uses AES-128-GCM only. The Retry tag, the key update ratchet, the
//! ChaCha20 mask, and the usage limits are tested but not wired, as in the old
//! tree.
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

// --------------------------------------------------------- //
// Private:

const HkdfSha256 = std.crypto.kdf.hkdf.HkdfSha256;
const Sha256 = std.crypto.hash.sha2.Sha256;
const Aes128 = std.crypto.core.aes.Aes128;
const Aes128Gcm = std.crypto.aead.aes_gcm.Aes128Gcm;
const ChaCha20IETF = std.crypto.stream.chacha.ChaCha20IETF;

// --------------------------------------------------------- //
// Public:

/// AES-128-GCM keys of one level.
pub const AesKeys = @import("AesKeys.zig");

/// ChaCha20-Poly1305 keys of one level.
pub const ChaChaKeys = @import("ChaChaKeys.zig");

/// The Initial secrets of a connection.
pub const InitialSecrets = @import("InitialSecrets.zig");

/// The fixed Retry key and nonce.
pub const RetryKeyNonce = @import("RetryKeyNonce.zig");

/// The AEAD functions of QUIC version 1.
pub const AeadId = @import("aead_id.zig").AeadId;

/// The action the usage accounting requires.
pub const Action = @import("key_action.zig").Action;

/// Per-key usage accounting.
pub const KeyUsage = @import("KeyUsage.zig");

/// One SHA-256 block, the width of every schedule secret.
pub const HASH_LENGTH = Sha256.digest_length;

/// A schedule secret, one SHA-256 block wide.
pub const Secret = [HASH_LENGTH]u8;

/// The QUIC version 1 Initial salt (RFC 9001 5.2).
pub const initial_salt = [_]u8{
    0x38, 0x76, 0x2c, 0xf7, 0xf5, 0x59, 0x34, 0xb3, 0x4d, 0x17,
    0x9a, 0xe6, 0xa4, 0xc8, 0x0c, 0xad, 0xcc, 0xbb, 0x7f, 0x0a,
};

/// The published version-1 Retry secret (RFC 9001 5.8). The fixed Retry key and
/// nonce derive from it.
pub const RETRY_SECRET = [_]u8{
    0xd9, 0xc9, 0x94, 0x3e, 0x61, 0x01, 0xfd, 0x20,
    0x00, 0x21, 0x50, 0x6b, 0xcc, 0x02, 0x81, 0x4c,
    0x73, 0x03, 0x0f, 0x25, 0xc7, 0x9d, 0x71, 0xce,
    0x87, 0x6e, 0xca, 0x87, 0x6e, 0x6f, 0xca, 0x8e,
};

/// ChaCha20-Poly1305 has a confidentiality limit past the 2^62 packet numbers, RFC
/// 9001 6.6 lets it be disregarded. The sentinel never trips the send check.
pub const CONFIDENTIALITY_DISREGARDED: u64 = std.math.maxInt(u64);

/// HKDF-Expand-Label (RFC 8446 7.1): the "tls13 " prefix, the bare label, and a context.
///
/// Note:
/// - `out` is at most 255 bytes, `label` at most 249, `context` at most one hash.
///   Every QUIC derivation stays far below.
///
/// Param:
/// out - []u8 (filled in place, its length is the requested width)
/// secret - Secret (the pseudorandom key)
/// label - []const u8 (the bare label, e.g. "quic key")
/// context - []const u8 (the context, empty for the QUIC key derivations)
///
/// Return:
/// - void
pub fn expandLabel(out: []u8, secret: Secret, label: []const u8, context: []const u8) void {
    const prefix = "tls13 ";

    var info: [2 + 1 + prefix.len + 255 + 1 + HASH_LENGTH]u8 = undefined;
    std.mem.writeInt(u16, info[0..2], @intCast(out.len), .big);
    info[2] = @intCast(prefix.len + label.len);
    @memcpy(info[3 .. 3 + prefix.len], prefix);
    @memcpy(info[3 + prefix.len .. 3 + prefix.len + label.len], label);

    const context_pos = 3 + prefix.len + label.len;
    info[context_pos] = @intCast(context.len);
    @memcpy(info[context_pos + 1 .. context_pos + 1 + context.len], context);

    HkdfSha256.expand(out, info[0 .. context_pos + 1 + context.len], secret);
}

/// Derive the client and server Initial secrets from the client's Destination
/// Connection ID (RFC 9001 5.2).
///
/// Param:
/// dcid - []const u8 (the DCID of the first client Initial)
///
/// Return:
/// - InitialSecrets (extract, client, server)
pub fn initialSecrets(dcid: []const u8) InitialSecrets {
    const initial = HkdfSha256.extract(&initial_salt, dcid);

    var client: Secret = undefined;
    var server: Secret = undefined;
    expandLabel(&client, initial, "client in", "");
    expandLabel(&server, initial, "server in", "");

    return .{
        .initial = initial,
        .client = client,
        .server = server,
    };
}

/// Build the AEAD nonce (RFC 9001 5.3): the packet number, left-padded to the IV
/// width, XORed with the IV.
///
/// Param:
/// iv - [12]u8 (the level IV)
/// packet_number - u64 (the full packet number)
///
/// Return:
/// - [12]u8 (the nonce)
pub fn aeadNonce(iv: [12]u8, packet_number: u64) [12]u8 {
    var nonce = iv;
    var pn_bytes: [8]u8 = undefined;
    std.mem.writeInt(u64, &pn_bytes, packet_number, .big);

    for (0..8) |i| nonce[12 - 8 + i] ^= pn_bytes[i];

    return nonce;
}

/// The AES header protection mask (RFC 9001 5.4.3): AES-ECB(hp, sample).
///
/// Param:
/// hp - [16]u8 (the header protection key)
/// sample - [16]u8 (the ciphertext sample)
///
/// Return:
/// - [16]u8 (the mask, the first 5 bytes are used)
pub fn headerMaskAes(hp: [16]u8, sample: [16]u8) [16]u8 {
    var mask: [16]u8 = undefined;
    Aes128.initEnc(hp).encrypt(&mask, &sample);

    return mask;
}

/// The ChaCha20 header protection mask (RFC 9001 5.4.4): the first 4 sample bytes
/// are the little-endian counter, the other 12 the nonce, run over 5 zero bytes.
///
/// Param:
/// hp - [32]u8 (the header protection key)
/// sample - [16]u8 (the ciphertext sample)
///
/// Return:
/// - [5]u8 (the mask)
pub fn headerMaskChaCha(hp: [32]u8, sample: [16]u8) [5]u8 {
    const counter = std.mem.readInt(u32, sample[0..4], .little);
    const nonce: [12]u8 = sample[4..16].*;

    var mask: [5]u8 = undefined;
    const zeros: [5]u8 = @splat(0);
    ChaCha20IETF.xor(&mask, &zeros, counter, hp, nonce);

    return mask;
}

/// The Retry Integrity Tag (RFC 9001 5.8): AES-128-GCM over an empty plaintext with
/// the Retry Pseudo-Packet as associated data.
///
/// Param:
/// key - [16]u8 (the fixed Retry key)
/// nonce - [12]u8 (the fixed Retry nonce)
/// pseudo_packet - []const u8 (ODCID Length, ODCID, and the Retry packet without its tag)
///
/// Return:
/// - [16]u8 (the tag)
pub fn retryTag(key: [16]u8, nonce: [12]u8, pseudo_packet: []const u8) [16]u8 {
    var tag: [Aes128Gcm.tag_length]u8 = undefined;
    var ciphertext: [0]u8 = undefined;
    Aes128Gcm.encrypt(&ciphertext, &tag, &[_]u8{}, pseudo_packet, nonce, key);

    return tag;
}

/// Derive the fixed version-1 Retry key and nonce (RFC 9001 5.8).
///
/// Return:
/// - RetryKeyNonce (key and nonce)
pub fn retryKeyNonce() RetryKeyNonce {
    var out: RetryKeyNonce = undefined;
    expandLabel(&out.key, RETRY_SECRET, "quic key", "");
    expandLabel(&out.nonce, RETRY_SECRET, "quic iv", "");

    return out;
}

/// The next traffic secret for a key update (RFC 9001 6.1): HKDF-Expand-Label of
/// the current one with "quic ku".
///
/// Param:
/// secret - Secret (the current traffic secret)
///
/// Return:
/// - Secret (the next generation)
pub fn nextKeyUpdateSecret(secret: Secret) Secret {
    var next: Secret = undefined;
    expandLabel(&next, secret, "quic ku", "");

    return next;
}

/// The confidentiality limit (RFC 9001 6.6): packets one key may encrypt before a
/// key update is mandatory.
///
/// Param:
/// aead - AeadId (the AEAD in use)
///
/// Return:
/// - u64 (the packet count, CONFIDENTIALITY_DISREGARDED for ChaCha20)
pub fn confidentialityLimit(aead: AeadId) u64 {
    return switch (aead) {
        .aes_128_gcm, .aes_256_gcm => 1 << 23,
        .chacha20_poly1305 => CONFIDENTIALITY_DISREGARDED,
    };
}

/// The integrity limit (RFC 9001 6.6): received packets that may fail
/// authentication before the connection MUST close with AEAD_LIMIT_REACHED.
///
/// Param:
/// aead - AeadId (the AEAD in use)
///
/// Return:
/// - u64 (the failure count)
pub fn integrityLimit(aead: AeadId) u64 {
    return switch (aead) {
        .aes_128_gcm, .aes_256_gcm => 1 << 52,
        .chacha20_poly1305 => 1 << 36,
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const ChaCha20Poly1305 = std.crypto.aead.chacha_poly.ChaCha20Poly1305;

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

test "zix http3 quic: crypto, initialSecrets follows RFC 9001 A.1" {
    const secrets = initialSecrets(&testHex("8394c8f03e515708"));
    const initial = testHex("7db5df06e7a69e432496adedb00851923595221596ae2ae9fb8115c1e9ed0a44");
    const client = testHex("c00cf151ca5be075ed0ebfb5c80323c42d6b7db67881289af4008f1f6c357aea");
    const server = testHex("3c199828fd139efd216c155ad844cc81fb82fa8d7446fa7d78be803acdda951b");

    try std.testing.expectEqualSlices(u8, &initial, &secrets.initial);
    try std.testing.expectEqualSlices(u8, &client, &secrets.client);
    try std.testing.expectEqualSlices(u8, &server, &secrets.server);
}

test "zix http3 quic: crypto, Initial keys follow RFC 9001 A.1" {
    const secrets = initialSecrets(&testHex("8394c8f03e515708"));
    const client_keys = AesKeys.fromSecret(secrets.client);
    const server_keys = AesKeys.fromSecret(secrets.server);

    try std.testing.expectEqualSlices(
        u8,
        &testHex("1f369613dd76d5467730efcbe3b1a22d"),
        &client_keys.key,
    );
    try std.testing.expectEqualSlices(u8, &testHex("fa044b2f42a3fd3b46fb255c"), &client_keys.iv);
    try std.testing.expectEqualSlices(
        u8,
        &testHex("9f50449e04a0e810283a1e9933adedd2"),
        &client_keys.hp,
    );
    try std.testing.expectEqualSlices(
        u8,
        &testHex("cf3a5331653c364c88f0f379b6067e37"),
        &server_keys.key,
    );
    try std.testing.expectEqualSlices(u8, &testHex("0ac1493ca1905853b0bba03e"), &server_keys.iv);
    try std.testing.expectEqualSlices(
        u8,
        &testHex("c206b8d9b9f0f37644430b490eeaa314"),
        &server_keys.hp,
    );
}

test "zix http3 quic: crypto, client Initial protection follows RFC 9001 A.2" {
    const secrets = initialSecrets(&testHex("8394c8f03e515708"));
    const client_keys = AesKeys.fromSecret(secrets.client);
    const header = testHex("c300000001088394c8f03e5157080000449e00000002");
    const pn_offset: usize = 18;
    const pn_length: usize = 4;
    const crypto_frame = testHex(
        "060040f1010000ed0303ebf8fa56f12939b9584a3896472ec40bb863cfd3e868" ++
            "04fe3a47f06a2b69484c000004130113020100" ++ "00c000000010000e00000b6578" ++
            "616d706c652e636f6dff01000100000a00080006001d00170018001000070005" ++
            "04616c706e000500050100000000003300260024001d00209370b2c9caa47fba" ++
            "baf4559fedba753de171fa71f50f1ce15d43e994ec74d748002b000302030400" ++
            "0d0010000e0403050306030203080408050806002d00020101001c0002400100" ++
            "3900320408ffffffffffffffff05048000ffff07048000ffff08011001048000" ++
            "75300901100f088394c8f03e5157080604" ++ "8000ffff",
    );

    var payload: [1162]u8 = @splat(0);
    @memcpy(payload[0..crypto_frame.len], &crypto_frame);

    const nonce = aeadNonce(client_keys.iv, 2);
    var ciphertext: [1162]u8 = undefined;
    var tag: [Aes128Gcm.tag_length]u8 = undefined;
    Aes128Gcm.encrypt(&ciphertext, &tag, &payload, &header, nonce, client_keys.key);

    const sample_start = pn_offset + 4 - header.len;
    const sample: [16]u8 = ciphertext[sample_start..][0..16].*;
    try std.testing.expectEqualSlices(u8, &testHex("d1b1c98dd7689fb8ec11d242b123dc9b"), &sample);

    const mask = headerMaskAes(client_keys.hp, sample);
    try std.testing.expectEqualSlices(u8, &testHex("437b9aec36"), mask[0..5]);

    var protected_header = header;
    protected_header[0] ^= mask[0] & 0x0f;
    for (0..pn_length) |i| protected_header[pn_offset + i] ^= mask[1 + i];

    const expected_header = testHex("c000000001088394c8f03e5157080000449e7b9aec34");
    try std.testing.expectEqualSlices(u8, &expected_header, &protected_header);
    try std.testing.expectEqualSlices(u8, &testHex("e221af44860018ab0856972e194cd934"), &tag);
}

test "zix http3 quic: crypto, Retry tag follows RFC 9001 A.4" {
    const fixed = retryKeyNonce();
    try std.testing.expectEqualSlices(
        u8,
        &testHex("be0c690b9f66575a1d766b54e368c84e"),
        &fixed.key,
    );
    try std.testing.expectEqualSlices(u8, &testHex("461599d35d632bf2239825bb"), &fixed.nonce);

    const odcid = testHex("8394c8f03e515708");
    const retry_no_tag = testHex("ff000000010008f067a5502a4262b5746f6b656e");

    var pseudo: [1 + odcid.len + retry_no_tag.len]u8 = undefined;
    pseudo[0] = @intCast(odcid.len);
    @memcpy(pseudo[1 .. 1 + odcid.len], &odcid);
    @memcpy(pseudo[1 + odcid.len ..], &retry_no_tag);

    const tag = retryTag(fixed.key, fixed.nonce, &pseudo);
    try std.testing.expectEqualSlices(u8, &testHex("04a265ba2eff4d829058fb3f0f2496ba"), &tag);
}

test "zix http3 quic: crypto, key update secret follows RFC 9001 A.5" {
    const secret: Secret =
        testHex("9ac312a7f877468ebe69422748ad00a15443f18203a07d6060f688f30f21632b");
    const next = testHex("1223504755036d556342ee9361d253421a826c9ecdf3c7148684b36b714881f9");

    try std.testing.expectEqualSlices(u8, &next, &nextKeyUpdateSecret(secret));
}

test "zix http3 quic: crypto, ChaCha20 short header protection follows RFC 9001 A.5" {
    const secret: Secret =
        testHex("9ac312a7f877468ebe69422748ad00a15443f18203a07d6060f688f30f21632b");
    const keys = ChaChaKeys.fromSecret(secret);
    const pn_length: usize = 3;
    const header = testHex("4200bff4");
    const plaintext = testHex("01");

    const nonce = aeadNonce(keys.iv, 654360564);
    try std.testing.expectEqualSlices(u8, &testHex("e0459b3474bdd0e46d417eb0"), &nonce);

    var sealed: [1 + ChaCha20Poly1305.tag_length]u8 = undefined;
    ChaCha20Poly1305.encrypt(sealed[0..1], sealed[1..], &plaintext, &header, nonce, keys.key);
    try std.testing.expectEqualSlices(
        u8,
        &testHex("655e5cd55c41f69080575d7999c25a5bfb"),
        &sealed,
    );

    const mask = headerMaskChaCha(keys.hp, sealed[1..17].*);
    try std.testing.expectEqualSlices(u8, &testHex("aefefe7d03"), &mask);

    var protected_header = header;
    protected_header[0] ^= mask[0] & 0x1f;
    for (0..pn_length) |i| protected_header[1 + i] ^= mask[1 + i];

    try std.testing.expectEqualSlices(u8, &testHex("4cfe4189"), &protected_header);
}

test "zix http3 quic: crypto, AEAD limits follow RFC 9001 6.6" {
    try std.testing.expectEqual(@as(u64, 1 << 23), confidentialityLimit(.aes_128_gcm));
    try std.testing.expectEqual(@as(u64, 1 << 23), confidentialityLimit(.aes_256_gcm));
    try std.testing.expectEqual(
        CONFIDENTIALITY_DISREGARDED,
        confidentialityLimit(.chacha20_poly1305),
    );
    try std.testing.expectEqual(@as(u64, 1 << 52), integrityLimit(.aes_128_gcm));
    try std.testing.expectEqual(@as(u64, 1 << 52), integrityLimit(.aes_256_gcm));
    try std.testing.expectEqual(@as(u64, 1 << 36), integrityLimit(.chacha20_poly1305));
}

test "zix http3 quic: crypto, a tampered tag fails to open" {
    const key: [16]u8 = @splat(0x2b);
    const nonce: [12]u8 = @splat(0x39);
    const header = "short-header";
    const plaintext = "PING-frame-payload";

    var ciphertext: [plaintext.len]u8 = undefined;
    var tag: [Aes128Gcm.tag_length]u8 = undefined;
    Aes128Gcm.encrypt(&ciphertext, &tag, plaintext, header, nonce, key);

    var recovered: [plaintext.len]u8 = undefined;
    try Aes128Gcm.decrypt(&recovered, &ciphertext, tag, header, nonce, key);
    try std.testing.expectEqualSlices(u8, plaintext, &recovered);

    var bad_tag = tag;
    bad_tag[0] ^= 0x01;
    const opened = Aes128Gcm.decrypt(&recovered, &ciphertext, bad_tag, header, nonce, key);

    try std.testing.expectError(error.AuthenticationFailed, opened);
}

test "zix http3 quic: crypto, a changed header fails to open" {
    const key: [16]u8 = @splat(0x2b);
    const nonce: [12]u8 = @splat(0x39);
    const plaintext = "PING-frame-payload";

    var ciphertext: [plaintext.len]u8 = undefined;
    var tag: [Aes128Gcm.tag_length]u8 = undefined;
    Aes128Gcm.encrypt(&ciphertext, &tag, plaintext, "short-header", nonce, key);

    var recovered: [plaintext.len]u8 = undefined;
    const opened = Aes128Gcm.decrypt(&recovered, &ciphertext, tag, "Short-header", nonce, key);

    try std.testing.expectError(error.AuthenticationFailed, opened);
}

test "zix http3 quic: crypto, aeadNonce of packet 0 is the IV" {
    const iv: [12]u8 = @splat(0x5a);

    try std.testing.expectEqualSlices(u8, &iv, &aeadNonce(iv, 0));
}

