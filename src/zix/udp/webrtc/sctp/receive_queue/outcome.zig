//! ZIX Webrtc sctp receive queue outcome
//!
//! ### file: src/zix/udp/webrtc/sctp/receive_queue/outcome.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What recording a TSN did.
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

/// What recording a TSN did.
pub const Outcome = enum {
    /// Newly received and now tracked.
    RECORDED,
    /// Already known, and added to the duplicate report.
    DUPLICATE,
    /// No room to track it. Do not acknowledge it and do not deliver it.
    DROPPED,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: Outcome, members keep their order" {
    try std.testing.expect(@backingInt(Outcome.RECORDED) < @backingInt(Outcome.DROPPED));
}

test "zix webrtc sctp: Outcome, an unknown name has no member" {
    try std.testing.expect(std.meta.stringToEnum(Outcome, "RECORDED") == .RECORDED);
    try std.testing.expect(std.meta.stringToEnum(Outcome, "recorded") == null);
}

