//! ZIX Http3 quic ChaChaKeys
//!
//! ### file: src/zix/udp/http3/quic/ChaChaKeys.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! ChaCha20-Poly1305 packet protection material for one encryption level (RFC 9001
//! 5.1). The key and the header protection key are 32 bytes wide.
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
// Fields:

/// The AEAD key.
key: [32]u8,
/// The AEAD IV, XORed with the packet number into the nonce.
iv: [12]u8,
/// The header protection key.
hp: [32]u8,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Derive key, iv, and hp from a traffic secret (RFC 9001 5.1).
///
/// Param:
/// secret - crypto.Secret (the traffic secret of the level)
///
/// Return:
/// - Self (the three keys)
pub fn fromSecret(secret: crypto.Secret) Self {
    var keys: Self = undefined;
    crypto.expandLabel(&keys.key, secret, "quic key", "");
    crypto.expandLabel(&keys.iv, secret, "quic iv", "");
    crypto.expandLabel(&keys.hp, secret, "quic hp", "");

    return keys;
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

test "zix http3 quic: ChaChaKeys, fromSecret follows RFC 9001 A.5" {
    const secret: crypto.Secret =
        testHex("9ac312a7f877468ebe69422748ad00a15443f18203a07d6060f688f30f21632b");
    const key = testHex("c6d98ff3441c3fe1b2182094f69caa2ed4b716b65488960a7a984979fb23e1c8");
    const hp = testHex("25a282b9e82f06f21f488917a4fc8f1b73573685608597d0efcb076b0ab7a7a4");
    const keys = fromSecret(secret);

    try std.testing.expectEqualSlices(u8, &key, &keys.key);
    try std.testing.expectEqualSlices(u8, &testHex("e0459b3474bdd0e44a41c144"), &keys.iv);
    try std.testing.expectEqualSlices(u8, &hp, &keys.hp);
}

