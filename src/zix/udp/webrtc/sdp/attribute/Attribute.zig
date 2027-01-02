//! ZIX Webrtc sdp attribute Attribute
//!
//! ### file: src/zix/udp/webrtc/sdp/attribute/Attribute.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One attribute, borrowed from the description it came from.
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
// Fields:

name: []const u8,
/// Null for the bare form, where presence is the whole meaning.
value: ?[]const u8,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Whether this is the bare form.
///
/// Return:
/// - bool
pub fn isFlag(self: Self) bool {
    return self.value == null;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sdp: Attribute, the bare form is a flag" {
    const attribute: Self = .{
        .name = "ice-lite",
        .value = null,
    };

    try std.testing.expect(attribute.isFlag());
}

test "zix webrtc sdp: Attribute, an empty value is not a flag" {
    const attribute: Self = .{
        .name = "mid",
        .value = "",
    };

    try std.testing.expect(!attribute.isFlag());
}

