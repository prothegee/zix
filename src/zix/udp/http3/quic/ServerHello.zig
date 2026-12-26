//! ZIX Http3 quic ServerHello
//!
//! ### file: src/zix/udp/http3/quic/ServerHello.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The ServerHello as a CRYPTO frame plus the handshake state it set up: the ECDHE
//! shared secret, the Handshake keys, and the transcript through ServerHello.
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
const HandshakeKeys = @import("HandshakeKeys.zig");

// --------------------------------------------------------- //
// Fields:

/// The CRYPTO frame of the server Initial packet, a view into the caller's buffer.
frames: []const u8,
/// The X25519 shared secret.
shared: [32]u8,
/// The Handshake level keys of both directions.
keys: HandshakeKeys,
/// The transcript through ClientHello and ServerHello.
transcript: tlz.key_schedule.Transcript,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: ServerHello, keeps the frame and the shared secret" {
    const AesKeys = @import("AesKeys.zig");
    const initial: Self = .{
        .frames = "crypto",
        .shared = @splat(7),
        .keys = .{
            .server = AesKeys.fromSecret(@splat(1)),
            .client = AesKeys.fromSecret(@splat(2)),
            .handshake_secret = @splat(3),
            .server_traffic = @splat(1),
            .client_traffic = @splat(2),
        },
        .transcript = tlz.key_schedule.Transcript.init(),
    };

    try std.testing.expectEqualStrings("crypto", initial.frames);
    try std.testing.expectEqual(@as(u8, 7), initial.shared[31]);
}

