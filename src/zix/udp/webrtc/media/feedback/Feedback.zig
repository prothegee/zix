//! ZIX Webrtc media feedback Feedback
//!
//! ### file: src/zix/udp/webrtc/media/feedback/Feedback.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One feedback packet, borrowed from the datagram it came in.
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
const feedback = @import("../feedback.zig");

// --------------------------------------------------------- //
// Fields:

/// Whoever is complaining.
sender_ssrc: u32,
/// The stream being complained about. Zero on a payload format that names no single stream.
media_ssrc: u32,
/// The format-specific block, empty for a picture loss indication.
fci: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc media: feedback nackEntries, a block that is not whole entries is refused" {
    const ragged = Self{
        .sender_ssrc = 1,
        .media_ssrc = 2,
        .fci = &[_]u8{ 0, 1, 2 },
    };
    const empty = Self{
        .sender_ssrc = 1,
        .media_ssrc = 2,
        .fci = &.{},
    };

    try std.testing.expectError(
        error.ZixWebrtc_MediaFeedback_Truncated,
        feedback.nackEntries(ragged),
    );
    try std.testing.expectError(
        error.ZixWebrtc_MediaFeedback_Truncated,
        feedback.nackEntries(empty),
    );
}

