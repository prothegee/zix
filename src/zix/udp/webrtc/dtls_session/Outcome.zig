//! ZIX Webrtc dtls session Outcome
//!
//! ### file: src/zix/udp/webrtc/dtls_session/Outcome.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What one datagram did to the session.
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

/// The handshake completed on this datagram.
established: bool = false,
/// The session died on this datagram, or on the timeout that preceded it.
failed: bool = false,
/// Application records were taken out, see `nextAppData`.
delivered: bool = false,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc: dtls Outcome, the default reports nothing" {
    const outcome: Self = .{};

    try std.testing.expect(!outcome.established);
    try std.testing.expect(!outcome.failed);
    try std.testing.expect(!outcome.delivered);
}

test "zix webrtc: dtls Outcome, one flag leaves the others off" {
    const outcome: Self = .{ .established = true };

    try std.testing.expect(outcome.established);
    try std.testing.expect(!outcome.failed);
    try std.testing.expect(!outcome.delivered);
}

