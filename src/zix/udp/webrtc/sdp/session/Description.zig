//! ZIX Webrtc sdp session Description
//!
//! ### file: src/zix/udp/webrtc/sdp/session/Description.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A validated description, cut into regions.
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
const Section = @import("Section.zig");
const line = @import("../line.zig");

// --------------------------------------------------------- //
// Fields:

/// The whole text.
text: []const u8,
/// Everything before the first `m=` line, being the session level.
session: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// Where the section starting at an offset ends, which is the next `m=` line or the end.
fn nextSectionAt(self: Self, offset: usize) usize {
    var iterator = line.Iterator{
        .text = self.text,
        .pos = offset,
    };

    // The first line the walk returns is the one at `offset`, so it is stepped over.
    _ = iterator.next();

    while (iterator.next()) |item| {
        if (item.kind == .MEDIA) return item.offset;
    }

    return self.text.len;
}

// --------------------------------------------------------- //
// Public:

/// How many media sections there are.
///
/// Return:
/// - usize
pub fn sectionCount(self: Self) usize {
    return line.count(self.text, .MEDIA);
}

/// One media section by position.
///
/// Param:
/// index - usize
///
/// Return:
/// - ?Section borrowing this description
pub fn section(self: Self, index: usize) ?Section {
    var seen: usize = 0;
    var iterator = line.Iterator{ .text = self.text };

    while (iterator.next()) |item| {
        if (item.kind != .MEDIA) continue;

        if (seen == index) return .{
            .media_value = item.value,
            .text = self.text[item.offset..self.nextSectionAt(item.offset)],
        };

        seen += 1;
    }

    return null;
}

/// The first media section describing a WebRTC data channel.
///
/// Note:
/// - A bundled session can carry audio, video, and one data channel section, and only the
///   last of those is one this endpoint answers.
///
/// Return:
/// - ?Section
pub fn dataChannelSection(self: Self) ?Section {
    var index: usize = 0;
    while (self.section(index)) |found| : (index += 1) {
        const parsed = found.mediaLine() catch |err| switch (err) {
            else => continue,
        };

        if (parsed.isDataChannel()) return found;
    }

    return null;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const TEST_TEXT = "v=0\r\n" ++
    "m=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:0\r\n" ++
    "m=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\na=mid:1\r\n";

test "zix webrtc sdp: Description, cuts the text into sections" {
    const description: Self = .{
        .text = TEST_TEXT,
        .session = TEST_TEXT[0..5],
    };

    try std.testing.expectEqual(@as(usize, 2), description.sectionCount());
    try std.testing.expect(std.mem.endsWith(u8, description.section(0).?.text, "a=mid:0\r\n"));
    try std.testing.expect(std.mem.endsWith(u8, description.section(1).?.text, "a=mid:1\r\n"));
    try std.testing.expect(description.section(2) == null);
}

test "zix webrtc sdp: Description, dataChannelSection passes the audio section over" {
    const description: Self = .{
        .text = TEST_TEXT,
        .session = TEST_TEXT[0..5],
    };
    const found = description.dataChannelSection().?;

    try std.testing.expect(std.mem.startsWith(u8, found.media_value, "application"));
}

test "zix webrtc sdp: Description, a session with no media has no section" {
    const description: Self = .{
        .text = "v=0\r\n",
        .session = "v=0\r\n",
    };

    try std.testing.expectEqual(@as(usize, 0), description.sectionCount());
    try std.testing.expect(description.dataChannelSection() == null);
}

