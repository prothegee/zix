//! ZIX Http3 quic InitialSecrets
//!
//! ### file: src/zix/udp/http3/quic/InitialSecrets.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The Initial secrets derived from the client's Destination Connection ID (RFC
//! 9001 5.2).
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

/// The HKDF-Extract output under the version-1 salt.
initial: [32]u8,
/// The client Initial traffic secret ("client in").
client: [32]u8,
/// The server Initial traffic secret ("server in").
server: [32]u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: InitialSecrets, keeps the three secrets apart" {
    const secrets: Self = .{
        .initial = @splat(1),
        .client = @splat(2),
        .server = @splat(3),
    };

    try std.testing.expectEqual(@as(u8, 1), secrets.initial[0]);
    try std.testing.expectEqual(@as(u8, 2), secrets.client[31]);
    try std.testing.expectEqual(@as(u8, 3), secrets.server[15]);
}

