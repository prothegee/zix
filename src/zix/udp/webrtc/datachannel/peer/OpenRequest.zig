//! ZIX Webrtc datachannel peer OpenRequest
//!
//! ### file: src/zix/udp/webrtc/datachannel/peer/OpenRequest.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What to open a channel with.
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
const channel = @import("../channel.zig");
const dcep = @import("../dcep.zig");

// --------------------------------------------------------- //
// Fields:

options: channel.Options = .{},
priority: u16 = @backingInt(dcep.Priority.NORMAL),
/// Names the channel for the application, and may be empty.
label: []const u8 = "",
/// A subprotocol name, empty when unspecified.
protocol: []const u8 = "",

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc datachannel: OpenRequest, the default opens an unnamed channel" {
    const request: Self = .{};

    try std.testing.expectEqual(@as(usize, 0), request.label.len);
    try std.testing.expectEqual(@as(usize, 0), request.protocol.len);
    try std.testing.expectEqual(@as(u16, @backingInt(dcep.Priority.NORMAL)), request.priority);
}

test "zix webrtc datachannel: OpenRequest, a label past MAX_OPEN_BYTES is not checked here" {
    const long: [1024]u8 = @splat('a');
    const request: Self = .{ .label = &long };

    try std.testing.expectEqual(@as(usize, 1024), request.label.len);
}

