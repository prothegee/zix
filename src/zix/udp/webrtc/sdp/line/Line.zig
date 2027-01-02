//! ZIX Webrtc sdp line Line
//!
//! ### file: src/zix/udp/webrtc/sdp/line/Line.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One line, borrowed from the description it came from.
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
const Kind = @import("kind.zig").Kind;

// --------------------------------------------------------- //
// Fields:

kind: Kind,
/// Everything after the equals sign, with the terminator taken off and nothing trimmed.
value: []const u8,
/// Where the type character sits in the text this was read from, which is what lets a
/// caller cut the text into regions without walking it twice.
offset: usize,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sdp: Line, keeps where it starts" {
    const line: Self = .{
        .kind = .MEDIA,
        .value = "audio 9 UDP/TLS/RTP/SAVPF 111",
        .offset = 40,
    };

    try std.testing.expectEqual(@as(usize, 40), line.offset);
}

test "zix webrtc sdp: Line, a value of spaces is not trimmed" {
    const line: Self = .{
        .kind = .SESSION_NAME,
        .value = " ",
        .offset = 0,
    };

    try std.testing.expectEqualStrings(" ", line.value);
}

