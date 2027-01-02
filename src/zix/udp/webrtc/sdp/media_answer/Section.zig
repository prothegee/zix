//! ZIX Webrtc sdp media answer Section
//!
//! ### file: src/zix/udp/webrtc/sdp/media_answer/Section.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What was written back for one section.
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
const direction_mod = @import("../direction.zig");

// --------------------------------------------------------- //
// Fields:

/// The section text, borrowing the caller's buffer.
text: []const u8,
/// Whether the stream was carried or refused.
carried: bool,
/// The direction this endpoint answered with, meaningful only when carried.
direction: direction_mod.Direction,
/// How many payload types the answer kept.
format_count: usize,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sdp: answer Section, a carried section has a direction" {
    const section: Self = .{
        .text = "m=video 9 UDP/TLS/RTP/SAVPF 96\r\n",
        .carried = true,
        .direction = .SENDRECV,
        .format_count = 1,
    };

    try std.testing.expect(section.carried);
    try std.testing.expectEqual(direction_mod.Direction.SENDRECV, section.direction);
}

test "zix webrtc sdp: answer Section, a refused section keeps no format" {
    const section: Self = .{
        .text = "m=video 0 UDP/TLS/RTP/SAVPF 96\r\n",
        .carried = false,
        .direction = .INACTIVE,
        .format_count = 0,
    };

    try std.testing.expect(!section.carried);
    try std.testing.expectEqual(@as(usize, 0), section.format_count);
}

