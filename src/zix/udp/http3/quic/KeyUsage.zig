//! ZIX Http3 quic KeyUsage
//!
//! ### file: src/zix/udp/http3/quic/KeyUsage.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Per-key usage accounting for one key phase (RFC 9001 6.6): packets sent against
//! the confidentiality limit, failed authentications against the integrity limit.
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
const AeadId = @import("aead_id.zig").AeadId;
const Action = @import("key_action.zig").Action;

// --------------------------------------------------------- //
// Fields:

/// The AEAD the key phase uses.
aead: AeadId,
/// Packets sent under this key.
encrypted_packets: u64 = 0,
/// Received packets that failed authentication across the connection.
auth_failures: u64 = 0,
/// False when the peer cannot take a key update.
key_update_possible: bool = true,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Account one packet about to be sent.
///
/// Note:
/// - At the confidentiality limit a key update is mandatory before sending more,
///   and when one is impossible the connection MUST close.
///
/// Return:
/// - Action (what the endpoint must do)
pub fn onSend(self: *Self) Action {
    self.encrypted_packets += 1;

    if (self.encrypted_packets < crypto.confidentialityLimit(self.aead)) return .ok;

    return if (self.key_update_possible) .initiate_key_update else .close_aead_limit_reached;
}

/// Account one received packet that failed authentication.
///
/// Return:
/// - Action (`.close_aead_limit_reached` at the integrity limit, else `.ok`)
pub fn onAuthFailure(self: *Self) Action {
    self.auth_failures += 1;

    if (self.auth_failures >= crypto.integrityLimit(self.aead)) return .close_aead_limit_reached;

    return .ok;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: KeyUsage, AES asks a key update at the confidentiality limit" {
    var usage: Self = .{
        .aead = .aes_128_gcm,
        .encrypted_packets = (1 << 23) - 2,
    };

    try std.testing.expectEqual(Action.ok, usage.onSend());
    try std.testing.expectEqual(Action.initiate_key_update, usage.onSend());
}

test "zix http3 quic: KeyUsage, no key update at the limit closes" {
    var usage: Self = .{
        .aead = .aes_128_gcm,
        .encrypted_packets = (1 << 23) - 1,
        .key_update_possible = false,
    };

    try std.testing.expectEqual(Action.close_aead_limit_reached, usage.onSend());
}

test "zix http3 quic: KeyUsage, ChaCha20 disregards the confidentiality limit" {
    var usage: Self = .{
        .aead = .chacha20_poly1305,
        .encrypted_packets = 1 << 40,
    };

    try std.testing.expectEqual(Action.ok, usage.onSend());
}

test "zix http3 quic: KeyUsage, closes at the integrity limit" {
    var usage: Self = .{
        .aead = .aes_128_gcm,
        .auth_failures = (1 << 52) - 2,
    };

    try std.testing.expectEqual(Action.ok, usage.onAuthFailure());
    try std.testing.expectEqual(Action.close_aead_limit_reached, usage.onAuthFailure());
}

