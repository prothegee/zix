//! ZIX Http3 quic AesKeys
//!
//! ### file: src/zix/udp/http3/quic/AesKeys.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! AES-128-GCM packet protection material for one encryption level (RFC 9001 5.1):
//! the AEAD key, the IV, and the header protection key.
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
key: [16]u8,
/// The AEAD IV, XORed with the packet number into the nonce.
iv: [12]u8,
/// The header protection key.
hp: [16]u8,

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

test "zix http3 quic: AesKeys, fromSecret is deterministic" {
    const secret: crypto.Secret = @splat(0x11);
    const first = fromSecret(secret);
    const second = fromSecret(secret);

    try std.testing.expectEqualSlices(u8, &first.key, &second.key);
    try std.testing.expectEqualSlices(u8, &first.iv, &second.iv);
    try std.testing.expectEqualSlices(u8, &first.hp, &second.hp);
}

test "zix http3 quic: AesKeys, key and hp differ by label" {
    const keys = fromSecret(@splat(0x22));

    try std.testing.expect(!std.mem.eql(u8, &keys.key, &keys.hp));
}

