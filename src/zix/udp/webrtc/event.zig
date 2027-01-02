//! ZIX Webrtc event
//!
//! ### file: src/zix/udp/webrtc/event.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What woke a handler: a channel that opened, a channel that closed, or a message.
//!
//! ### note:
//!
//! A message payload is borrowed and valid for the length of the handler call. Anything
//! worth keeping is copied.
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
const Message = @import("Message.zig");

// --------------------------------------------------------- //
// Public:

/// Something the application has to know about.
pub const Event = union(enum) {
    /// A channel is usable, carrying its stream identifier.
    CHANNEL_OPEN: u16,
    /// A channel finished closing and its identifier is free again.
    CHANNEL_CLOSED: u16,
    /// A message arrived on an open channel.
    MESSAGE: Message,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc: event, a channel event carries the stream identifier" {
    const open: Event = .{ .CHANNEL_OPEN = 3 };
    const closed: Event = .{ .CHANNEL_CLOSED = 3 };

    try std.testing.expectEqual(@as(u16, 3), open.CHANNEL_OPEN);
    try std.testing.expectEqual(@as(u16, 3), closed.CHANNEL_CLOSED);
}

test "zix webrtc: event, MESSAGE carries the message it was built with" {
    const event: Event = .{
        .MESSAGE = .{
            .channel = 5,
            .kind = .BINARY,
            .payload = "bytes",
        },
    };

    try std.testing.expectEqual(@as(u16, 5), event.MESSAGE.channel);
    try std.testing.expectEqual(.BINARY, event.MESSAGE.kind);
    try std.testing.expectEqualStrings("bytes", event.MESSAGE.payload);
}

