//! ZIX Http3 quic HandshakeKeys
//!
//! ### file: src/zix/udp/http3/quic/HandshakeKeys.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The Handshake level QUIC keys of both directions plus the secrets the rest of
//! the handshake needs (RFC 8446 7.1, RFC 9001 5).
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
const AesKeys = @import("AesKeys.zig");

// --------------------------------------------------------- //
// Fields:

/// Keys that seal server packets, from the server handshake traffic secret.
server: AesKeys,
/// Keys that open client packets, from the client handshake traffic secret.
client: AesKeys,
/// The handshake secret, the salt of the later master secret.
handshake_secret: crypto.Secret,
/// The server handshake traffic secret, the server Finished key derives from it.
server_traffic: crypto.Secret,
/// The client handshake traffic secret, the client Finished check derives from it.
client_traffic: crypto.Secret,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: HandshakeKeys, keeps both directions apart" {
    const keys: Self = .{
        .server = AesKeys.fromSecret(@splat(1)),
        .client = AesKeys.fromSecret(@splat(2)),
        .handshake_secret = @splat(3),
        .server_traffic = @splat(1),
        .client_traffic = @splat(2),
    };

    try std.testing.expect(!std.mem.eql(u8, &keys.server.key, &keys.client.key));
    try std.testing.expectEqual(@as(u8, 3), keys.handshake_secret[0]);
}

