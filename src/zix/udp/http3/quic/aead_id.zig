//! ZIX Http3 quic aead id
//!
//! ### file: src/zix/udp/http3/quic/aead_id.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The AEAD functions QUIC version 1 uses with the TLS 1.3 cipher suites zix offers
//! (RFC 9001 5.3).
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
// Public:

/// One AEAD function.
pub const AeadId = enum {
    aes_128_gcm,
    aes_256_gcm,
    chacha20_poly1305,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: aead id, has the three TLS 1.3 AEADs" {
    try std.testing.expectEqual(@as(usize, 3), @typeInfo(AeadId).@"enum".field_names.len);
}

test "zix http3 quic: aead id, names follow the cipher suites" {
    try std.testing.expectEqualStrings("chacha20_poly1305", @tagName(AeadId.chacha20_poly1305));
}

