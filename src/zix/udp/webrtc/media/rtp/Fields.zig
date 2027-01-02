//! ZIX Webrtc media rtp Fields
//!
//! ### file: src/zix/udp/webrtc/media/rtp/Fields.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The fields `write` needs, for a packet with no CSRC list and no extension.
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

marker: bool = false,
payload_type: u7,
sequence: u16,
timestamp: u32,
ssrc: u32,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc media: rtp Fields, the marker is off by default" {
    const fields: Self = .{
        .payload_type = 96,
        .sequence = 1,
        .timestamp = 2,
        .ssrc = 3,
    };

    try std.testing.expect(!fields.marker);
}

test "zix webrtc media: rtp Fields, the largest payload type is 127" {
    const fields: Self = .{
        .payload_type = std.math.maxInt(u7),
        .sequence = 0,
        .timestamp = 0,
        .ssrc = 0,
    };

    try std.testing.expectEqual(@as(u7, 127), fields.payload_type);
}

