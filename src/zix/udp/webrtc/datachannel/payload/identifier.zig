//! ZIX Webrtc datachannel payload identifier
//!
//! ### file: src/zix/udp/webrtc/datachannel/payload/identifier.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The identifiers a data channel may carry.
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

/// The identifiers a data channel may carry.
pub const Identifier = enum(u32) {
    /// Data Channel Establishment Protocol, never user data (RFC 8832 8.1).
    DCEP = 50,
    /// A non-empty string.
    STRING = 51,
    /// Deprecated, identifier-based fragmentation of binary data.
    BINARY_PARTIAL = 52,
    /// Non-empty binary data.
    BINARY = 53,
    /// Deprecated, identifier-based fragmentation of a string.
    STRING_PARTIAL = 54,
    /// An empty string, carried as one zero byte.
    STRING_EMPTY = 56,
    /// Empty binary data, carried as one zero byte.
    BINARY_EMPTY = 57,
    _,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc datachannel: payload identifiers, the registry numbers match RFC 8831 8" {
    try std.testing.expectEqual(@as(u32, 50), @backingInt(Identifier.DCEP));
    try std.testing.expectEqual(@as(u32, 51), @backingInt(Identifier.STRING));
    try std.testing.expectEqual(@as(u32, 52), @backingInt(Identifier.BINARY_PARTIAL));
    try std.testing.expectEqual(@as(u32, 53), @backingInt(Identifier.BINARY));
    try std.testing.expectEqual(@as(u32, 54), @backingInt(Identifier.STRING_PARTIAL));
    try std.testing.expectEqual(@as(u32, 56), @backingInt(Identifier.STRING_EMPTY));
    try std.testing.expectEqual(@as(u32, 57), @backingInt(Identifier.BINARY_EMPTY));
}

test "zix webrtc datachannel: payload identifierFor, a non-empty message is plain" {
    try std.testing.expectEqual(Identifier.STRING, payload.identifierFor(.STRING, 5));
    try std.testing.expectEqual(Identifier.BINARY, payload.identifierFor(.BINARY, 1));
}

test "zix webrtc datachannel: payload identifierFor, an empty message is marked empty" {
    try std.testing.expectEqual(Identifier.STRING_EMPTY, payload.identifierFor(.STRING, 0));
    try std.testing.expectEqual(Identifier.BINARY_EMPTY, payload.identifierFor(.BINARY, 0));
}

