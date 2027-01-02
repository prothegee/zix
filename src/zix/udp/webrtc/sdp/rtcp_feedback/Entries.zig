//! ZIX Webrtc sdp rtcp feedback Entries
//!
//! ### file: src/zix/udp/webrtc/sdp/rtcp_feedback/Entries.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A walk over the feedback entries that cover one payload type.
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
const Feedback = @import("Feedback.zig");
const attribute = @import("../attribute.zig");
const rtcp_feedback = @import("../rtcp_feedback.zig");

// --------------------------------------------------------- //
// Fields:

/// The media section, borrowed.
section: []const u8,
payload_type: u7,
walk: attribute.Iterator,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// The next entry covering the payload type, or null at the end.
///
/// Return:
/// - ?Feedback borrowing the section
pub fn next(self: *Self) ?Feedback {
    while (self.walk.next()) |entry| {
        if (!std.mem.eql(u8, entry.name, rtcp_feedback.ATTRIBUTE)) continue;

        const value = entry.value orelse continue;
        const parsed = rtcp_feedback.read(value) catch |err| switch (err) {
            else => continue,
        };

        if (parsed.covers(self.payload_type)) return parsed;
    }

    return null;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testEntries(section: []const u8, payload_type: u7) Self {
    return rtcp_feedback.begin(section, payload_type);
}

test "zix webrtc sdp: rtcp feedback Entries, gives only the entries of the type" {
    var entries = testEntries(
        "a=rtcp-fb:96 nack\r\na=rtcp-fb:97 nack\r\na=rtcp-fb:* ccm fir\r\n",
        96,
    );

    try std.testing.expectEqualStrings("nack", entries.next().?.kind);
    try std.testing.expectEqualStrings("ccm", entries.next().?.kind);
    try std.testing.expect(entries.next() == null);
}

test "zix webrtc sdp: rtcp feedback Entries, a malformed entry is skipped" {
    var entries = testEntries("a=rtcp-fb:abc nack\r\na=rtcp-fb:96 nack pli\r\n", 96);

    try std.testing.expectEqualStrings("pli", entries.next().?.parameter.?);
    try std.testing.expect(entries.next() == null);
}

