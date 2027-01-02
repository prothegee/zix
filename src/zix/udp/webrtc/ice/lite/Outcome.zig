//! ZIX Webrtc ice lite Outcome
//!
//! ### file: src/zix/udp/webrtc/ice/lite/Outcome.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What one datagram did.
//!
//! ### note:
//!
//! - reply null means send nothing, which covers every silent-discard case: not STUN, malformed,
//!   a class or method this agent does not answer, a missing or broken FINGERPRINT, and an `out`
//!   too small to hold the response.
//! - authenticated says the check carried credentials that verified, which is the first moment
//!   the peer's address is worth acting on. nominated says that check also carried
//!   USE-CANDIDATE.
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

reply: ?[]const u8 = null,
authenticated: bool = false,
nominated: bool = false,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc ice: lite Outcome, the default is silent and unauthenticated" {
    const outcome: Self = .{};

    try std.testing.expect(outcome.reply == null);
    try std.testing.expect(!outcome.authenticated);
    try std.testing.expect(!outcome.nominated);
}

test "zix webrtc ice: lite Outcome, a refusal is a reply without authentication" {
    const outcome: Self = .{ .reply = "401" };

    try std.testing.expect(outcome.reply != null);
    try std.testing.expect(!outcome.authenticated);
}

