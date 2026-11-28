//! ZIX Http3 quic RetryKeyNonce
//!
//! ### file: src/zix/udp/http3/quic/RetryKeyNonce.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The fixed version-1 Retry key and nonce (RFC 9001 5.8).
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

// --------------------------------------------------------- //
// Fields:

/// The AES-128-GCM key of the Retry integrity tag.
key: [16]u8,
/// The nonce of the Retry integrity tag.
nonce: [12]u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: RetryKeyNonce, keeps the key and the nonce" {
    const fixed: Self = .{
        .key = @splat(0xbe),
        .nonce = @splat(0x46),
    };

    try std.testing.expectEqual(@as(u8, 0xbe), fixed.key[15]);
    try std.testing.expectEqual(@as(u8, 0x46), fixed.nonce[11]);
}

