//! ZIX Webrtc stun message fingerprint state
//!
//! ### file: src/zix/udp/webrtc/stun/message/fingerprint_state.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Whether a FINGERPRINT attribute was present, and if so whether its CRC matched.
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

/// Whether a FINGERPRINT attribute was present, and if so whether its CRC matched.
pub const FingerprintState = enum { ABSENT, VALID, INVALID };

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc stun: FingerprintState, an absent attribute is not an invalid one" {
    try std.testing.expect(FingerprintState.ABSENT != FingerprintState.INVALID);
}

test "zix webrtc stun: FingerprintState, an unknown name has no member" {
    try std.testing.expect(std.meta.stringToEnum(FingerprintState, "VALID") == .VALID);
    try std.testing.expect(std.meta.stringToEnum(FingerprintState, "valid") == null);
}

