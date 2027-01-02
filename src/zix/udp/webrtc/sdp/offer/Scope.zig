//! ZIX Webrtc sdp offer Scope
//!
//! ### file: src/zix/udp/webrtc/sdp/offer/Scope.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The three regions an attribute may be written in, in the order they are searched.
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
const attribute = @import("../attribute.zig");

// --------------------------------------------------------- //
// Fields:

/// The section being read.
section: []const u8,
/// The BUNDLE-tagged section, whose transport attributes apply to every bundled section
/// (RFC 8843 7.4). Absent when there is no group, or no section carries the first tag.
tagged: ?[]const u8,
/// The session level.
session: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// An attribute value from the first region that has one.
pub fn find(self: Self, name: []const u8) ?[]const u8 {
    if (attribute.findValue(self.section, name)) |found| return found;

    if (self.tagged) |region| {
        if (attribute.findValue(region, name)) |found| return found;
    }

    return attribute.findValue(self.session, name);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sdp: offer Scope, the section wins over the tag and the session" {
    const scope: Self = .{
        .section = "a=mid:own\r\n",
        .tagged = "a=mid:tagged\r\n",
        .session = "a=mid:session\r\n",
    };

    try std.testing.expectEqualStrings("own", scope.find("mid").?);
}

test "zix webrtc sdp: offer Scope, falls back to the tag and then to the session" {
    const scope: Self = .{
        .section = "",
        .tagged = "a=setup:active\r\n",
        .session = "a=setup:passive\r\na=mid:0\r\n",
    };

    try std.testing.expectEqualStrings("active", scope.find("setup").?);
    try std.testing.expectEqualStrings("0", scope.find("mid").?);
}

test "zix webrtc sdp: offer Scope, an attribute nobody has is null" {
    const scope: Self = .{
        .section = "",
        .tagged = null,
        .session = "",
    };

    try std.testing.expect(scope.find("mid") == null);
}

