//! ZIX Webrtc datachannel payload Message
//!
//! ### file: src/zix/udp/webrtc/datachannel/payload/Message.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One user message, as the application sees it.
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
const Kind = @import("kind.zig").Kind;

// --------------------------------------------------------- //
// Fields:

kind: Kind,
/// Borrowed from the caller. Empty whenever the identifier said the message was empty, no
/// matter what bytes actually arrived.
payload: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc datachannel: Message, borrows the bytes it was given" {
    const bytes = "hello";
    const message: Self = .{
        .kind = .STRING,
        .payload = bytes,
    };

    try std.testing.expect(message.payload.ptr == bytes.ptr);
}

test "zix webrtc datachannel: Message, an empty binary message keeps its kind" {
    const message: Self = .{
        .kind = .BINARY,
        .payload = "",
    };

    try std.testing.expectEqual(Kind.BINARY, message.kind);
    try std.testing.expectEqual(@as(usize, 0), message.payload.len);
}

