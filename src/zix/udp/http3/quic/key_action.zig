//! ZIX Http3 quic key action
//!
//! ### file: src/zix/udp/http3/quic/key_action.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What the AEAD usage accounting requires of the endpoint after one packet event
//! (RFC 9001 6.6).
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

/// The required action. The name `Action` follows the old public surface.
pub const Action = enum {
    /// Within both limits, keep using the keys.
    ok,
    /// The confidentiality limit is reached: a key update MUST happen before sending more.
    initiate_key_update,
    /// The integrity limit is reached, or no key update is possible at the
    /// confidentiality limit: close the connection with AEAD_LIMIT_REACHED.
    close_aead_limit_reached,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: key action, has the three outcomes" {
    try std.testing.expectEqual(@as(usize, 3), @typeInfo(Action).@"enum".field_names.len);
}

test "zix http3 quic: key action, ok is the first outcome" {
    try std.testing.expectEqual(@as(u2, 0), @backingInt(Action.ok));
}

