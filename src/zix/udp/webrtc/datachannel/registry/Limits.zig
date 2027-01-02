//! ZIX Webrtc datachannel registry Limits
//!
//! ### file: src/zix/udp/webrtc/datachannel/registry/Limits.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Ceilings that keep one peer from making this endpoint hold memory it did not choose to.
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

/// How many channels may exist at once, opened from either side.
max_channels: usize = 64,
/// Longest label this endpoint accepts.
max_label_bytes: usize = 256,
/// Longest protocol name this endpoint accepts.
max_protocol_bytes: usize = 64,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc datachannel: Limits, the defaults allow a labeled channel" {
    const limits: Self = .{};

    try std.testing.expect(limits.max_channels > 0);
    try std.testing.expect(limits.max_label_bytes >= limits.max_protocol_bytes);
}

test "zix webrtc datachannel: Limits, a zero ceiling is kept" {
    const limits: Self = .{ .max_channels = 0 };

    try std.testing.expectEqual(@as(usize, 0), limits.max_channels);
}

