//! ZIX Webrtc stun message Attribute
//!
//! ### file: src/zix/udp/webrtc/stun/message/Attribute.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One attribute of a parsed message.
//!
//! ### note:
//!
//! - value excludes the padding bytes, offset includes the header, so `bytes[offset]` is the
//!   first byte of the attribute type. FINGERPRINT needs that offset to know what the CRC
//!   covers.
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
const AttributeType = @import("attribute_type.zig").AttributeType;

// --------------------------------------------------------- //
// Fields:

kind: AttributeType,
value: []const u8,
offset: usize,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc stun: Attribute, keeps the type, the value, and the place" {
    const attribute: Self = .{
        .kind = .USERNAME,
        .value = "zixL:peer",
        .offset = 20,
    };

    try std.testing.expectEqual(AttributeType.USERNAME, attribute.kind);
    try std.testing.expectEqual(@as(usize, 20), attribute.offset);
}

test "zix webrtc stun: Attribute, a flag attribute has an empty value" {
    const attribute: Self = .{
        .kind = .USE_CANDIDATE,
        .value = "",
        .offset = 0,
    };

    try std.testing.expectEqual(@as(usize, 0), attribute.value.len);
}

