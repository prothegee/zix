//! ZIX Webrtc stun message integrity state
//!
//! ### file: src/zix/udp/webrtc/stun/message/integrity_state.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Whether a MESSAGE-INTEGRITY attribute was present, and if so whether its HMAC matched the
//! key.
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

/// Whether a MESSAGE-INTEGRITY attribute was present, and if so whether its HMAC matched the
/// key.
pub const IntegrityState = enum { ABSENT, VALID, INVALID };

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc stun: IntegrityState, an absent attribute is not an invalid one" {
    try std.testing.expect(IntegrityState.ABSENT != IntegrityState.INVALID);
}

test "zix webrtc stun: IntegrityState, an unknown name has no member" {
    try std.testing.expect(std.meta.stringToEnum(IntegrityState, "VALID") == .VALID);
    try std.testing.expect(std.meta.stringToEnum(IntegrityState, "valid") == null);
}

