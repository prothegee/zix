//! ZIX Webrtc stun message attribute type
//!
//! ### file: src/zix/udp/webrtc/stun/message/attribute_type.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Attribute type registry (RFC 8489 18.3, plus the ICE types RFC 8445 16.1 registers). A type
//! below 0x8000 is comprehension-required: a receiver that does not understand it cannot process
//! the message and must answer 420.
//!
//! ### note:
//!
//! - The four ICE types are here rather than in ice/, because the registry is one namespace and
//!   a type number understood by one file has to be understood by every file that scans for
//!   unknown attributes. Their values are decoded in ice/check.zig, which is where they mean
//!   something.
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

/// Attribute type registry (RFC 8489 18.3, plus the ICE types RFC 8445 16.1 registers). A type
/// below 0x8000 is comprehension-required: a receiver that does not understand it cannot process
/// the message and must answer 420.
///
/// Note:
/// - The four ICE types are here rather than in ice/, because the registry is one namespace and
///   a type number understood by one file has to be understood by every file that scans for
///   unknown attributes. Their values are decoded in ice/check.zig, which is where they mean
///   something.
pub const AttributeType = enum(u16) {
    MAPPED_ADDRESS = 0x0001,
    USERNAME = 0x0006,
    MESSAGE_INTEGRITY = 0x0008,
    ERROR_CODE = 0x0009,
    UNKNOWN_ATTRIBUTES = 0x000A,
    REALM = 0x0014,
    NONCE = 0x0015,
    MESSAGE_INTEGRITY_SHA256 = 0x001C,
    PASSWORD_ALGORITHM = 0x001D,
    USERHASH = 0x001E,
    XOR_MAPPED_ADDRESS = 0x0020,
    PRIORITY = 0x0024,
    USE_CANDIDATE = 0x0025,
    PASSWORD_ALGORITHMS = 0x8002,
    ALTERNATE_DOMAIN = 0x8003,
    SOFTWARE = 0x8022,
    ALTERNATE_SERVER = 0x8023,
    FINGERPRINT = 0x8028,
    ICE_CONTROLLED = 0x8029,
    ICE_CONTROLLING = 0x802A,
    _,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc stun: AttributeType, values are the registered numbers" {
    try std.testing.expectEqual(@as(u16, 0x0020), @backingInt(AttributeType.XOR_MAPPED_ADDRESS));
    try std.testing.expectEqual(@as(u16, 0x8028), @backingInt(AttributeType.FINGERPRINT));
}

test "zix webrtc stun: AttributeType, an unknown number keeps its value" {
    const unknown: AttributeType = @fromBackingInt(@as(u16, 0x7FFF));

    try std.testing.expectEqual(@as(u16, 0x7FFF), @backingInt(unknown));
}

