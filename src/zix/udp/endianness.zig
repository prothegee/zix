//! ZIX Udp endianness
//!
//! ### file: src/zix/udp/endianness.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Wire byte order of a typed UDP packet.
//!
//! ### note:
//!
//! The client converts every send and receive with it. The typed server relays
//! raw bytes and never converts, so client and server must agree on it.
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

/// Wire byte order of a typed packet.
pub const Endianness = enum(u8) {
    /// Same machine only, unsafe across platforms or languages.
    NATIVE,
    /// Recommended for cross-language peers (Go, C++, Rust) on modern hardware.
    LITTLE,
    /// Network byte order, for legacy or internet protocols.
    BIG,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix udp: endianness, NATIVE is backed by 0" {
    try std.testing.expectEqual(@as(u8, 0), @intFromEnum(Endianness.NATIVE));
}

test "zix udp: endianness, LITTLE is backed by 1" {
    try std.testing.expectEqual(@as(u8, 1), @intFromEnum(Endianness.LITTLE));
}

test "zix udp: endianness, BIG is backed by 2" {
    try std.testing.expectEqual(@as(u8, 2), @intFromEnum(Endianness.BIG));
}

test "zix udp: endianness, has exactly three members" {
    try std.testing.expectEqual(@as(usize, 3), @typeInfo(Endianness).@"enum".field_names.len);
}

test "zix udp: endianness, a backing value past BIG is not a member" {
    try std.testing.expectEqual(@as(?Endianness, null), std.enums.fromInt(Endianness, 3));
}

