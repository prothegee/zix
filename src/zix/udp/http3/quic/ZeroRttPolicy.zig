//! ZIX Http3 quic ZeroRttPolicy
//!
//! ### file: src/zix/udp/http3/quic/ZeroRttPolicy.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The server 0-RTT policy (RFC 9001 4.6.2): acceptance is the early_data extension
//! in EncryptedExtensions, a rejecting server processes no 0-RTT packet.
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

/// True when 0-RTT is accepted.
accepts: bool,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Whether EncryptedExtensions carries early_data (RFC 9001 4.6.2).
///
/// Return:
/// - bool (true only when accepted)
pub fn earlyDataInEncryptedExtensions(self: Self) bool {
    return self.accepts;
}

/// Whether a received 0-RTT packet may be processed (RFC 9001 4.6.2).
///
/// Return:
/// - bool (never when rejected)
pub fn mayProcessZeroRtt(self: Self) bool {
    return self.accepts;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: ZeroRttPolicy, a rejecting policy processes no 0-RTT" {
    const policy: Self = .{
        .accepts = false,
    };

    try std.testing.expect(!policy.earlyDataInEncryptedExtensions());
    try std.testing.expect(!policy.mayProcessZeroRtt());
}

test "zix http3 quic: ZeroRttPolicy, an accepting policy signals early_data" {
    const policy: Self = .{
        .accepts = true,
    };

    try std.testing.expect(policy.earlyDataInEncryptedExtensions());
    try std.testing.expect(policy.mayProcessZeroRtt());
}

