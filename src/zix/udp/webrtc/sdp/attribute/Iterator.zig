//! ZIX Webrtc sdp attribute Iterator
//!
//! ### file: src/zix/udp/webrtc/sdp/attribute/Iterator.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Walks the attributes of a validated region.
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
const Attribute = @import("Attribute.zig");
const attribute = @import("../attribute.zig");
const line = @import("../line.zig");

// --------------------------------------------------------- //
// Fields:

lines: line.Iterator,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Start over a region.
///
/// Param:
/// text - []const u8 (validated description or section)
///
/// Return:
/// - Iterator
pub fn begin(text: []const u8) Self {
    return .{ .lines = .{ .text = text } };
}

/// The next attribute, or null at the end of the region.
///
/// Return:
/// - ?Attribute
pub fn next(self: *Self) ?Attribute {
    while (self.lines.next()) |item| {
        if (item.kind != .ATTRIBUTE) continue;

        return attribute.read(item.value);
    }

    return null;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const sample: []const u8 =
    "v=0\r\n" ++
    "a=group:BUNDLE 0\r\n" ++
    "a=ice-lite\r\n" ++
    "m=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\n" ++
    "a=mid:0\r\n" ++
    "a=sctp-port:5000\r\n";

test "zix webrtc sdp: attribute iterate, only attribute lines come back" {
    var iterator = Self.begin(sample);

    try std.testing.expectEqualStrings("group", iterator.next().?.name);
    try std.testing.expectEqualStrings("ice-lite", iterator.next().?.name);
    try std.testing.expectEqualStrings("mid", iterator.next().?.name);
    try std.testing.expectEqualStrings("sctp-port", iterator.next().?.name);
    try std.testing.expect(iterator.next() == null);
}

