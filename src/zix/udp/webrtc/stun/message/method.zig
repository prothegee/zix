//! ZIX Webrtc stun message method
//!
//! ### file: src/zix/udp/webrtc/stun/message/method.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Message method. RFC 8489 defines Binding alone, any other value decodes as an unnamed tag so
//! an extension method (TURN Allocate, for one) round-trips without being understood.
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
// Public:

/// Message method. RFC 8489 defines Binding alone, any other value decodes as an unnamed tag so
/// an extension method (TURN Allocate, for one) round-trips without being understood.
pub const Method = enum(u12) {
    BINDING = 0x001,
    _,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc stun: stun Method, BINDING is 1" {
    try std.testing.expectEqual(@as(u12, 1), @backingInt(Method.BINDING));
}

test "zix webrtc stun: stun Method, an extension method keeps its number" {
    const allocate: Method = @fromBackingInt(@as(u12, 0x003));

    try std.testing.expectEqual(@as(u12, 3), @backingInt(allocate));
}

