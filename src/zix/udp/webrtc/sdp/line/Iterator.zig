//! ZIX Webrtc sdp line Iterator
//!
//! ### file: src/zix/udp/webrtc/sdp/line/Iterator.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Walks the lines of a validated description.
//!
//! ### note:
//!
//! - Only construct this over text `validate` has accepted.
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
const Kind = @import("kind.zig").Kind;
const Line = @import("Line.zig");
const Walker = @import("Walker.zig");
const line = @import("../line.zig");

// --------------------------------------------------------- //
// Fields:

text: []const u8,
pos: usize = 0,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// The next line, or null at the end.
///
/// Return:
/// - ?Line
pub fn next(self: *Self) ?Line {
    var walker = Walker{
        .text = self.text,
        .pos = self.pos,
        .line_at = self.pos,
    };

    while (walker.nextRaw()) |raw| {
        const start = walker.line_at;
        self.pos = walker.pos;

        if (raw.len < line.MIN_LINE_LEN) continue;

        return .{
            .kind = @fromBackingInt(@intCast(raw[0])),
            .value = raw[2..],
            .offset = start,
        };
    }

    self.pos = walker.pos;

    return null;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const sample: []const u8 =
    "v=0\r\n" ++
    "o=- 4611731400430051336 2 IN IP4 127.0.0.1\r\n" ++
    "s=-\r\n" ++
    "t=0 0\r\n" ++
    "a=group:BUNDLE 0\r\n" ++
    "m=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\n" ++
    "a=mid:0\r\n";

test "zix webrtc sdp: line iterate, every line comes back in order" {
    var iterator = Self{ .text = sample };

    try std.testing.expectEqual(Kind.VERSION, iterator.next().?.kind);
    try std.testing.expectEqual(Kind.ORIGIN, iterator.next().?.kind);
    try std.testing.expectEqual(Kind.SESSION_NAME, iterator.next().?.kind);
    try std.testing.expectEqual(Kind.TIME, iterator.next().?.kind);
    try std.testing.expectEqual(Kind.ATTRIBUTE, iterator.next().?.kind);
    try std.testing.expectEqual(Kind.MEDIA, iterator.next().?.kind);
    try std.testing.expectEqual(Kind.ATTRIBUTE, iterator.next().?.kind);
    try std.testing.expect(iterator.next() == null);
}

test "zix webrtc sdp: line iterate, the value keeps everything after the equals sign" {
    var iterator = Self{ .text = "a=msid-semantic: WMS\r\n" };
    const item = iterator.next().?;

    // The leading space is part of what a browser sends, so trimming it here would change the
    // value under whoever reads it.
    try std.testing.expectEqualStrings("msid-semantic: WMS", item.value);
}

test "zix webrtc sdp: line iterate, a bare newline ends a line just as well" {
    var iterator = Self{ .text = "v=0\no=- 1 2 IN IP4 0.0.0.0\n" };

    try std.testing.expectEqualStrings("0", iterator.next().?.value);
    try std.testing.expectEqualStrings("- 1 2 IN IP4 0.0.0.0", iterator.next().?.value);
    try std.testing.expect(iterator.next() == null);
}

test "zix webrtc sdp: line iterate, the two terminators can be mixed" {
    var iterator = Self{ .text = "v=0\r\ns=-\nt=0 0\r\n" };

    try std.testing.expectEqual(Kind.VERSION, iterator.next().?.kind);
    try std.testing.expectEqual(Kind.SESSION_NAME, iterator.next().?.kind);
    try std.testing.expectEqual(Kind.TIME, iterator.next().?.kind);
    try std.testing.expect(iterator.next() == null);
}

test "zix webrtc sdp: line iterate, a last line with no terminator is still a line" {
    var iterator = Self{ .text = "v=0\r\na=mid:0" };

    _ = iterator.next();

    try std.testing.expectEqualStrings("mid:0", iterator.next().?.value);
}

test "zix webrtc sdp: line iterate, empty lines are passed over" {
    var iterator = Self{ .text = "v=0\r\n\r\n\r\ns=-\r\n" };

    try std.testing.expectEqual(Kind.VERSION, iterator.next().?.kind);
    try std.testing.expectEqual(Kind.SESSION_NAME, iterator.next().?.kind);
    try std.testing.expect(iterator.next() == null);
}

test "zix webrtc sdp: line iterate, an empty description gives nothing" {
    var iterator = Self{ .text = "" };

    try std.testing.expect(iterator.next() == null);
}

test "zix webrtc sdp: line kind, an unregistered type character survives as itself" {
    var iterator = Self{ .text = "q=something\r\n" };
    const item = iterator.next().?;

    try std.testing.expectEqual(@as(u8, 'q'), @backingInt(item.kind));
}

test "zix webrtc sdp: line iterate, the offset points at the type character" {
    var iterator = Self{ .text = sample };

    while (iterator.next()) |item| {
        try std.testing.expectEqual(@backingInt(item.kind), sample[item.offset]);
        try std.testing.expectEqual(@as(u8, '='), sample[item.offset + 1]);
    }
}

test "zix webrtc sdp: line iterate, the offset survives an empty line before it" {
    const text = "v=0\r\n\r\nm=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\n";

    var iterator = Self{ .text = text };
    _ = iterator.next();

    const media = iterator.next().?;

    try std.testing.expectEqualStrings("m=application", text[media.offset..][0..13]);
}

