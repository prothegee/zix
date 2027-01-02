//! ZIX Webrtc sdp line Walker
//!
//! ### file: src/zix/udp/webrtc/sdp/line/Walker.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Splits text into lines on either terminator, keeping neither.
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

text: []const u8,
pos: usize = 0,
/// Where the line most recently returned starts.
line_at: usize = 0,

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// Take off the carriage return a CRLF leaves behind.
fn trimReturn(raw: []const u8) []const u8 {
    if (raw.len != 0 and raw[raw.len - 1] == '\r') return raw[0 .. raw.len - 1];

    return raw;
}

// --------------------------------------------------------- //
// Public:

/// The next line as it stands, empty ones included.
pub fn nextRaw(self: *Self) ?[]const u8 {
    if (self.pos >= self.text.len) return null;

    const start = self.pos;
    self.line_at = start;
    const end = std.mem.indexOfScalarPos(u8, self.text, start, '\n') orelse {
        self.pos = self.text.len;

        return trimReturn(self.text[start..]);
    };

    self.pos = end + 1;

    return trimReturn(self.text[start..end]);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sdp: Walker, CRLF and bare LF both end a line" {
    var walker: Self = .{ .text = "v=0\r\ns=-\nt=0 0" };

    try std.testing.expectEqualStrings("v=0", walker.nextRaw().?);
    try std.testing.expectEqualStrings("s=-", walker.nextRaw().?);
    try std.testing.expectEqual(@as(usize, 5), walker.line_at);
    try std.testing.expectEqualStrings("t=0 0", walker.nextRaw().?);
    try std.testing.expect(walker.nextRaw() == null);
}

test "zix webrtc sdp: Walker, an empty line is returned" {
    var walker: Self = .{ .text = "\r\n" };

    try std.testing.expectEqualStrings("", walker.nextRaw().?);
    try std.testing.expect(walker.nextRaw() == null);
}

test "zix webrtc sdp: Walker, a carriage return inside a line stays" {
    var walker: Self = .{ .text = "a\rb\n" };

    try std.testing.expectEqualStrings("a\rb", walker.nextRaw().?);
}

