//! ZIX Http3 quic quic_tls
//!
//! ### file: src/zix/udp/http3/quic/quic_tls.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The TLS over QUIC glue (RFC 9001 4): the per level quic key, CRYPTO stream
//! reassembly, the TLS 1.3 floor, the Initial key discard, and the 0-RTT policy.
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
const crypto = @import("crypto.zig");

// --------------------------------------------------------- //
// Public:

/// One CRYPTO stream.
pub const CryptoStream = @import("CryptoStream.zig");

/// The connection role.
pub const Endpoint = @import("endpoint.zig").Endpoint;

/// The Initial key holder.
pub const InitialKeys = @import("InitialKeys.zig");

/// The server 0-RTT policy.
pub const ZeroRttPolicy = @import("ZeroRttPolicy.zig");

/// The TLS 1.3 version code in supported_versions (RFC 8446 4.2.1).
pub const TLS_1_3: u16 = 0x0304;

/// zix rejects 0-RTT: no session resumption, so no early data keys.
pub const DEFAULT_ZERO_RTT: ZeroRttPolicy = .{
    .accepts = false,
};

/// Derive a level's packet protection key with "quic key" (RFC 9001 5.1). The
/// width follows the AEAD: 16 bytes for AES-128-GCM, 32 for ChaCha20-Poly1305.
///
/// Param:
/// out - []u8 (the key, its length is the width)
/// secret - crypto.Secret (the level traffic secret)
///
/// Return:
/// - void
pub fn quicKey(out: []u8, secret: crypto.Secret) void {
    crypto.expandLabel(out, secret, "quic key", "");
}

/// Derive the client Initial secret from the Destination Connection ID (RFC 9001 5.2).
///
/// Param:
/// dcid - []const u8 (the DCID of the first client Initial)
///
/// Return:
/// - crypto.Secret (the client Initial secret)
pub fn clientInitialSecret(dcid: []const u8) crypto.Secret {
    return crypto.initialSecrets(dcid).client;
}

/// Whether the negotiated version is acceptable for QUIC (RFC 9001 4.2): TLS 1.3
/// or newer.
///
/// Param:
/// negotiated - u16 (the negotiated version code)
///
/// Return:
/// - bool (false below TLS 1.3)
pub fn tlsVersionAcceptable(negotiated: u16) bool {
    return negotiated >= TLS_1_3;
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

test "zix http3 quic: quic_tls, quicKey derives the RFC 9001 A.1 client Initial key" {
    var key: [16]u8 = undefined;
    quicKey(&key, clientInitialSecret(&testHex("8394c8f03e515708")));

    try std.testing.expectEqualSlices(u8, &testHex("1f369613dd76d5467730efcbe3b1a22d"), &key);
}

test "zix http3 quic: quic_tls, quicKey derives the RFC 9001 A.5 ChaCha20 key" {
    const secret: crypto.Secret =
        testHex("9ac312a7f877468ebe69422748ad00a15443f18203a07d6060f688f30f21632b");
    const want = testHex("c6d98ff3441c3fe1b2182094f69caa2ed4b716b65488960a7a984979fb23e1c8");
    var key: [32]u8 = undefined;
    quicKey(&key, secret);

    try std.testing.expectEqualSlices(u8, &want, &key);
}

test "zix http3 quic: quic_tls, tlsVersionAcceptable holds the TLS 1.3 floor" {
    try std.testing.expect(tlsVersionAcceptable(0x0304));
    try std.testing.expect(tlsVersionAcceptable(0x0305));
    try std.testing.expect(!tlsVersionAcceptable(0x0303));
}

test "zix http3 quic: quic_tls, DEFAULT_ZERO_RTT rejects 0-RTT" {
    try std.testing.expect(!DEFAULT_ZERO_RTT.mayProcessZeroRtt());
}

