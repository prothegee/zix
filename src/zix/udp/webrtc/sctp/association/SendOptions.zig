//! ZIX Webrtc sctp association SendOptions
//!
//! ### file: src/zix/udp/webrtc/sctp/association/SendOptions.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! How one message is sent.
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
const send_queue = @import("../send_queue.zig");

// --------------------------------------------------------- //
// Fields:

/// Chosen by the application. SCTP passes it through untouched.
payload_protocol: u32 = 0,
/// Deliver without waiting for earlier messages on the same stream.
unordered: bool = false,
/// How hard to try before giving up, for a partially reliable channel.
reliability: send_queue.Reliability = .{},

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: SendOptions, the default is ordered and reliable" {
    const options: Self = .{};
    const reliable: send_queue.Reliability = .{};

    try std.testing.expect(!options.unordered);
    try std.testing.expectEqual(reliable, options.reliability);
}

test "zix webrtc sctp: SendOptions, any payload protocol number passes" {
    const options: Self = .{ .payload_protocol = std.math.maxInt(u32) };

    try std.testing.expectEqual(@as(u32, 0xFFFF_FFFF), options.payload_protocol);
}

