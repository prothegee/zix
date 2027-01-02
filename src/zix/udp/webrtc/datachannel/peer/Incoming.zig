//! ZIX Webrtc datachannel peer Incoming
//!
//! ### file: src/zix/udp/webrtc/datachannel/peer/Incoming.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One message that arrived on a channel.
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
const payload_mod = @import("../payload.zig");

// --------------------------------------------------------- //
// Fields:

stream_identifier: u16,
kind: payload_mod.Kind,
/// Borrowed. Valid until the next call on this peer.
payload: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc datachannel: Incoming, names the stream the message came on" {
    const incoming: Self = .{
        .stream_identifier = 3,
        .kind = .STRING,
        .payload = "text",
    };

    try std.testing.expectEqual(@as(u16, 3), incoming.stream_identifier);
    try std.testing.expectEqualStrings("text", incoming.payload);
}

test "zix webrtc datachannel: Incoming, an empty message is still a message" {
    const incoming: Self = .{
        .stream_identifier = 0,
        .kind = .BINARY,
        .payload = "",
    };

    try std.testing.expectEqual(payload_mod.Kind.BINARY, incoming.kind);
    try std.testing.expectEqual(@as(usize, 0), incoming.payload.len);
}

