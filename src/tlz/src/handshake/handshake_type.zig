//! TLZ handshake type
//!
//! ### file: src/tlz/src/handshake/handshake_type.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! TLS 1.3 handshake message type identifiers (RFC 8446 section 4).
//!
//! ### note:
//!
//! The enum is non-exhaustive, so an unknown message type from a peer still decodes.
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

/// The msg_type byte of a handshake message.
pub const HandshakeType = enum(u8) {
    CLIENT_HELLO = 1,
    SERVER_HELLO = 2,
    /// TLS 1.3 post-handshake (RFC 8446 4.6.1).
    NEW_SESSION_TICKET = 4,
    ENCRYPTED_EXTENSIONS = 8,
    CERTIFICATE = 11,
    /// TLS 1.2 only (RFC 5246 7.4.3).
    SERVER_KEY_EXCHANGE = 12,
    CERTIFICATE_REQUEST = 13,
    /// TLS 1.2 only (RFC 5246 7.4.5).
    SERVER_HELLO_DONE = 14,
    CERTIFICATE_VERIFY = 15,
    /// TLS 1.2 only (RFC 5246 7.4.7).
    CLIENT_KEY_EXCHANGE = 16,
    FINISHED = 20,
    /// TLS 1.3 only (RFC 8446 4.6.3).
    KEY_UPDATE = 24,
    _,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "tlz handshake: handshake_type, hello values follow RFC 8446" {
    try std.testing.expectEqual(@as(u8, 1), @intFromEnum(HandshakeType.CLIENT_HELLO));
    try std.testing.expectEqual(@as(u8, 2), @intFromEnum(HandshakeType.SERVER_HELLO));
    try std.testing.expectEqual(
        @as(u8, 8),
        @intFromEnum(HandshakeType.ENCRYPTED_EXTENSIONS),
    );
}

test "tlz handshake: handshake_type, authentication values follow RFC 8446" {
    try std.testing.expectEqual(@as(u8, 11), @intFromEnum(HandshakeType.CERTIFICATE));
    try std.testing.expectEqual(
        @as(u8, 13),
        @intFromEnum(HandshakeType.CERTIFICATE_REQUEST),
    );
    try std.testing.expectEqual(
        @as(u8, 15),
        @intFromEnum(HandshakeType.CERTIFICATE_VERIFY),
    );
    try std.testing.expectEqual(@as(u8, 20), @intFromEnum(HandshakeType.FINISHED));
}

test "tlz handshake: handshake_type, TLS 1.2 key exchange values follow RFC 5246" {
    try std.testing.expectEqual(
        @as(u8, 12),
        @intFromEnum(HandshakeType.SERVER_KEY_EXCHANGE),
    );
    try std.testing.expectEqual(@as(u8, 14), @intFromEnum(HandshakeType.SERVER_HELLO_DONE));
    try std.testing.expectEqual(
        @as(u8, 16),
        @intFromEnum(HandshakeType.CLIENT_KEY_EXCHANGE),
    );
}

test "tlz handshake: handshake_type, unknown value round trips" {
    const unknown: HandshakeType = @enumFromInt(0x63);

    try std.testing.expectEqual(@as(u8, 0x63), @intFromEnum(unknown));
}

test "tlz handshake: handshake_type, post-handshake values follow RFC 8446" {
    try std.testing.expectEqual(@as(u8, 4), @intFromEnum(HandshakeType.NEW_SESSION_TICKET));
    try std.testing.expectEqual(@as(u8, 24), @intFromEnum(HandshakeType.KEY_UPDATE));
}

