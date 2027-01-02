//! ZIX Webrtc datachannel payload kind
//!
//! ### file: src/zix/udp/webrtc/datachannel/payload/kind.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What the application handed over, before its length decides the identifier.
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
const payload = @import("../payload.zig");

// --------------------------------------------------------- //
// Public:

/// What the application handed over, before its length decides the identifier.
pub const Kind = enum {
    STRING,
    BINARY,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc datachannel: payload read, a string comes back with its bytes" {
    const message = try payload.read(51, "hello");

    try std.testing.expectEqual(Kind.STRING, message.kind);
    try std.testing.expectEqualStrings("hello", message.payload);
}

test "zix webrtc datachannel: payload read, binary comes back with its bytes" {
    const message = try payload.read(53, &.{ 0x01, 0x02 });

    try std.testing.expectEqual(Kind.BINARY, message.kind);
    try std.testing.expectEqualSlices(u8, &.{ 0x01, 0x02 }, message.payload);
}

test "zix webrtc datachannel: payload read, an empty identifier drops the zero byte" {
    const text = try payload.read(56, &payload.EMPTY_PAYLOAD);
    const bytes = try payload.read(57, &payload.EMPTY_PAYLOAD);

    try std.testing.expectEqual(Kind.STRING, text.kind);
    try std.testing.expectEqual(@as(usize, 0), text.payload.len);
    try std.testing.expectEqual(Kind.BINARY, bytes.kind);
    try std.testing.expectEqual(@as(usize, 0), bytes.payload.len);
}

test "zix webrtc datachannel: payload round trip, an empty string survives send and receive" {
    const identifier = payload.identifierFor(.STRING, 0);
    const wire = payload.payloadFor("");

    const message = try payload.read(@backingInt(identifier), wire);

    try std.testing.expectEqual(Kind.STRING, message.kind);
    try std.testing.expectEqual(@as(usize, 0), message.payload.len);
}

