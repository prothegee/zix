//! ZIX Webrtc Message
//!
//! ### file: src/zix/udp/webrtc/Message.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One message that arrived on a data channel.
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
const Kind = @import("datachannel/payload.zig").Kind;

// --------------------------------------------------------- //
// Fields:

/// The stream identifier the channel sits on, and what a reply is addressed to.
channel: u16,
kind: Kind,
/// Borrowed. Valid for the length of the handler call.
payload: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc: Message, names the channel a reply goes to" {
    const message: Self = .{
        .channel = 2,
        .kind = .STRING,
        .payload = "hi",
    };

    try std.testing.expectEqual(@as(u16, 2), message.channel);
    try std.testing.expectEqualStrings("hi", message.payload);
}

test "zix webrtc: Message, an empty message keeps its kind" {
    const message: Self = .{
        .channel = 0,
        .kind = .BINARY,
        .payload = "",
    };

    try std.testing.expectEqual(Kind.BINARY, message.kind);
    try std.testing.expectEqual(@as(usize, 0), message.payload.len);
}

