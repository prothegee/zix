//! ZIX Webrtc datachannel channel Options
//!
//! ### file: src/zix/udp/webrtc/datachannel/channel/Options.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! How a channel sends, in the terms an application uses.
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

// --------------------------------------------------------- //
// Fields:

/// Deliver messages in the order they were sent.
ordered: bool = true,
/// Give up on a message after this many retransmissions.
max_retransmits: ?u16 = null,
/// Give up on a message this long after it was handed over.
max_lifetime_ms: ?u32 = null,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc datachannel: channel options, a round trip through DCEP keeps the properties" {
    const original: Self = .{
        .ordered = false,
        .max_retransmits = 3,
    };

    const channel_type = try channel.channelTypeFor(original);
    const parameter = channel.reliabilityParameterFor(original);
    const restored = try channel.optionsFor(channel_type, parameter);

    try std.testing.expectEqual(original.ordered, restored.ordered);
    try std.testing.expectEqual(original.max_retransmits, restored.max_retransmits);
    try std.testing.expectEqual(original.max_lifetime_ms, restored.max_lifetime_ms);
}

