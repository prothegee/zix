//! ZIX Webrtc datachannel dcep Open
//!
//! ### file: src/zix/udp/webrtc/datachannel/dcep/Open.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A DATA_CHANNEL_OPEN as it arrived or as it will go out.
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
const ChannelType = @import("channel_type.zig").ChannelType;
const dcep = @import("../dcep.zig");

// --------------------------------------------------------- //
// Fields:

channel_type: ChannelType,
priority: u16,
/// A retransmission count or a lifetime in milliseconds, depending on the channel type, and
/// meaningless on a reliable channel.
reliability_parameter: u32,
/// Borrowed. Names the channel for the application, and may be empty.
label: []const u8,
/// Borrowed. A subprotocol name, empty when unspecified.
protocol: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc datachannel: dcep openLen, the length matches what was written" {
    const open: Self = .{
        .channel_type = .RELIABLE,
        .priority = 256,
        .reliability_parameter = 0,
        .label = "chat",
        .protocol = "zix",
    };

    var buf: [64]u8 = undefined;
    const message = try dcep.writeOpen(&buf, open);

    try std.testing.expectEqual(dcep.openLen(open), message.len);
}

