//! ZIX Webrtc connection Outcome
//!
//! ### file: src/zix/udp/webrtc/connection/Outcome.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What one datagram, or one tick, did.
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

/// The DTLS handshake completed, so the association exists from here on.
established: bool = false,
/// Messages may be waiting, see `nextEvent`.
delivered: bool = false,
/// A media packet was opened and is waiting for whoever forwards it, see `openedMedia`.
media: bool = false,
/// A receiver asked for a keyframe, see `takeKeyframeRequest`.
keyframe_requested: bool = false,
/// The connection is finished and the engine should drop it.
dead: bool = false,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc: Outcome, the default reports nothing" {
    const outcome: Self = .{};

    try std.testing.expect(!outcome.established);
    try std.testing.expect(!outcome.delivered);
    try std.testing.expect(!outcome.media);
    try std.testing.expect(!outcome.keyframe_requested);
    try std.testing.expect(!outcome.dead);
}

test "zix webrtc: Outcome, one flag leaves the others off" {
    const outcome: Self = .{ .established = true };

    try std.testing.expect(outcome.established);
    try std.testing.expect(!outcome.delivered);
    try std.testing.expect(!outcome.media);
    try std.testing.expect(!outcome.keyframe_requested);
    try std.testing.expect(!outcome.dead);
}

