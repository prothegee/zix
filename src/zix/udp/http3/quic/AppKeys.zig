//! ZIX Http3 quic AppKeys
//!
//! ### file: src/zix/udp/http3/quic/AppKeys.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The 1-RTT application QUIC keys of both directions (RFC 8446 7.1, RFC 9001 5).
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
const AesKeys = @import("AesKeys.zig");

// --------------------------------------------------------- //
// Fields:

/// Keys that seal server packets, from the server application traffic secret.
server: AesKeys,
/// Keys that open client packets, from the client application traffic secret.
client: AesKeys,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: AppKeys, keeps both directions apart" {
    const keys: Self = .{
        .server = AesKeys.fromSecret(@splat(1)),
        .client = AesKeys.fromSecret(@splat(2)),
    };

    try std.testing.expect(!std.mem.eql(u8, &keys.server.iv, &keys.client.iv));
}

