//! ZIX Webrtc sdp line
//!
//! ### file: src/zix/udp/webrtc/sdp/line.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! SDP line syntax (RFC 8866 5).
//!
//! ### note:
//!
//! - Lines end with CRLF, and RFC 8866 5 says a parser should also accept a single LF. Browsers
//!   send CRLF and signaling paths that pass descriptions through text handling do not always
//!   keep it, so both are taken here and CRLF is what goes out.
//! - The type is exactly one character and it is case-sensitive. There is no continuation and no
//!   folding, so a line is a line.
//! - The value is everything after the equals sign, untrimmed. A leading space is part of some
//!   values a browser sends, and deciding what is padding belongs to whoever reads the field.
//! - A whole description is validated first, so walking it afterwards cannot fail and no caller
//!   repeats the check. Same shape as the SCTP chunk and parameter readers.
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

pub const Error = error{
    /// A line without a type character followed by an equals sign.
    ZixWebrtc_SdpLine_Malformed,
    /// The output buffer is too small.
    ZixWebrtc_SdpLine_NoSpace,
};

/// What ends a line on the way out.
pub const TERMINATOR: []const u8 = "\r\n";

/// The shortest a line can be, being a type, an equals sign, and an empty value.
pub const MIN_LINE_LEN: usize = 2;

/// One line, borrowed from the description it came from.
pub const Line = @import("line/Line.zig");

/// Walks the lines of a validated description.
pub const Iterator = @import("line/Iterator.zig");

/// Splits text into lines on either terminator, keeping neither.
pub const Walker = @import("line/Walker.zig");

/// The line types RFC 8866 5 defines.
pub const Kind = @import("line/kind.zig").Kind;

/// Check that every line in a description has a type and an equals sign.
///
/// Note:
/// - Empty lines are allowed and skipped. A description that came through a text channel often
///   picks one up at the end, and refusing it would reject a description that is otherwise fine.
///
/// Param:
/// text - []const u8 (a whole session description)
///
/// Return:
/// - void
/// - Error.ZixWebrtc_SdpLine_Malformed
pub fn validate(text: []const u8) Error!void {
    var walker = Walker{ .text = text };

    while (walker.nextRaw()) |raw| {
        if (raw.len == 0) continue;
        if (raw.len < MIN_LINE_LEN) return Error.ZixWebrtc_SdpLine_Malformed;
        if (raw[1] != '=') return Error.ZixWebrtc_SdpLine_Malformed;
    }
}

/// The first line of a given type.
///
/// Param:
/// text - []const u8 (validated description or section)
/// kind - Kind
///
/// Return:
/// - ?Line
pub fn find(text: []const u8, kind: Kind) ?Line {
    var iterator = Iterator{ .text = text };

    while (iterator.next()) |item| {
        if (item.kind == kind) return item;
    }

    return null;
}

/// How many lines of a given type there are.
///
/// Param:
/// text - []const u8 (validated description or section)
/// kind - Kind
///
/// Return:
/// - usize
pub fn count(text: []const u8, kind: Kind) usize {
    var found: usize = 0;
    var iterator = Iterator{ .text = text };

    while (iterator.next()) |item| {
        if (item.kind == kind) found += 1;
    }

    return found;
}

/// How many bytes a line will take once written.
///
/// Param:
/// value - []const u8
///
/// Return:
/// - usize
pub fn writtenLen(value: []const u8) usize {
    return MIN_LINE_LEN + value.len + TERMINATOR.len;
}

/// Write one line, terminator included.
///
/// Param:
/// out - []u8 (buffer to write into, from its start)
/// kind - Kind
/// value - []const u8 (everything after the equals sign)
///
/// Return:
/// - []const u8, the whole line
/// - Error.ZixWebrtc_SdpLine_NoSpace
pub fn write(out: []u8, kind: Kind, value: []const u8) Error![]const u8 {
    const total = writtenLen(value);

    if (out.len < total) return Error.ZixWebrtc_SdpLine_NoSpace;

    out[0] = @backingInt(kind);
    out[1] = '=';
    @memcpy(out[MIN_LINE_LEN..][0..value.len], value);
    @memcpy(out[MIN_LINE_LEN + value.len ..][0..TERMINATOR.len], TERMINATOR);

    return out[0..total];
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

test "zix webrtc sdp: line validate, a well formed description passes" {
    try validate(sample);
}

test "zix webrtc sdp: line validate, a line without an equals sign is refused" {
    try std.testing.expectError(
        error.ZixWebrtc_SdpLine_Malformed,
        validate("v=0\r\nbroken\r\n"),
    );
}

test "zix webrtc sdp: line validate, a one character line is refused" {
    try std.testing.expectError(error.ZixWebrtc_SdpLine_Malformed, validate("v=0\r\nx\r\n"));
}

test "zix webrtc sdp: line validate, a trailing empty line is allowed" {
    try validate("v=0\r\n\r\n");
    try validate("v=0\r\n");
    try validate("v=0");
}

test "zix webrtc sdp: line find, the first line of a type comes back" {
    const item = find(sample, .MEDIA) orelse return error.TestUnexpectedResult;

    try std.testing.expectEqualStrings(
        "application 9 UDP/DTLS/SCTP webrtc-datachannel",
        item.value,
    );
}

test "zix webrtc sdp: line find, a type that is not there gives null" {
    try std.testing.expect(find(sample, .CONNECTION) == null);
}

test "zix webrtc sdp: line find, the first of several is the one returned" {
    const item = find(sample, .ATTRIBUTE) orelse return error.TestUnexpectedResult;

    try std.testing.expectEqualStrings("group:BUNDLE 0", item.value);
}

test "zix webrtc sdp: line count, repeated types are counted" {
    try std.testing.expectEqual(@as(usize, 2), count(sample, .ATTRIBUTE));
    try std.testing.expectEqual(@as(usize, 1), count(sample, .MEDIA));
    try std.testing.expectEqual(@as(usize, 0), count(sample, .CONNECTION));
}

test "zix webrtc sdp: line write, the line ends with CRLF" {
    var buf: [32]u8 = undefined;
    const written = try write(&buf, .VERSION, "0");

    try std.testing.expectEqualStrings("v=0\r\n", written);
}

test "zix webrtc sdp: line write, an empty value is still a line" {
    var buf: [8]u8 = undefined;

    try std.testing.expectEqualStrings("s=\r\n", try write(&buf, .SESSION_NAME, ""));
}

test "zix webrtc sdp: line write, a buffer one byte short errors" {
    var buf: [4]u8 = undefined;

    try std.testing.expectError(error.ZixWebrtc_SdpLine_NoSpace, write(&buf, .VERSION, "0"));
}

test "zix webrtc sdp: line write, what was written reads back the same" {
    var buf: [64]u8 = undefined;
    const written = try write(&buf, .MEDIA, "application 9 UDP/DTLS/SCTP webrtc-datachannel");

    try validate(written);

    const item = find(written, .MEDIA) orelse return error.TestUnexpectedResult;

    try std.testing.expectEqualStrings(
        "application 9 UDP/DTLS/SCTP webrtc-datachannel",
        item.value,
    );
}

test "zix webrtc sdp: line writtenLen, the length matches what was written" {
    var buf: [64]u8 = undefined;
    const written = try write(&buf, .ATTRIBUTE, "mid:0");

    try std.testing.expectEqual(writtenLen("mid:0"), written.len);
}

