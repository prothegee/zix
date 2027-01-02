//! ZIX Webrtc sdp builder
//!
//! ### file: src/zix/udp/webrtc/sdp/builder.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! SDP output buffer (RFC 8866 5).
//!
//! ### note:
//!
//! - This exists because a description is written by more than one file. answer.zig writes the
//!   session level and media_answer.zig writes a section, both into the same buffer, and each
//!   keeping its own copy of the same append loop is how the two drift apart.
//! - Every append is bounds-checked and reports `Error.ZixWebrtc_SdpBuilder_NoSpace` rather than
//!   truncating. A truncated description parses as a valid shorter one, so silently dropping the
//!   tail produces an answer that looks fine and is missing a fingerprint.
//! - `at` is public so a caller can take the slice written so far, and hand the remaining room
//!   to another writer without copying anything.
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

/// The most digits an unsigned 64-bit number takes.
pub const MAX_DIGITS: usize = 20;

/// Appends lines to one buffer, tracking how far along it is.
pub const Builder = @import("builder/Builder.zig");

/// Write an unsigned number in base ten.
///
/// Param:
/// out - *[MAX_DIGITS]u8 (scratch, must outlive the result)
/// value - u64
///
/// Return:
/// - []const u8 borrowing `out`
pub fn writeNumber(out: *[MAX_DIGITS]u8, value: u64) []const u8 {
    var digits: [MAX_DIGITS]u8 = undefined;
    var count: usize = 0;
    var left = value;

    while (true) {
        digits[count] = '0' + @as(u8, @intCast(left % 10));
        count += 1;
        left /= 10;

        if (left == 0) break;
    }

    for (0..count) |index| out[index] = digits[count - 1 - index];

    return out[0..count];
}

/// Copy into a buffer already known to be long enough.
///
/// Param:
/// out - []u8
/// text - []const u8
///
/// Return:
/// - usize, how many bytes were copied
pub fn copy(out: []u8, text: []const u8) usize {
    @memcpy(out[0..text.len], text);

    return text.len;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sdp: builder writeNumber, the edges write correctly" {
    var digits: [MAX_DIGITS]u8 = undefined;

    try std.testing.expectEqualStrings("0", writeNumber(&digits, 0));
    try std.testing.expectEqualStrings("9", writeNumber(&digits, 9));
    try std.testing.expectEqualStrings("10", writeNumber(&digits, 10));
    try std.testing.expectEqualStrings(
        "18446744073709551615",
        writeNumber(&digits, std.math.maxInt(u64)),
    );
}

test "zix webrtc sdp: builder copy, it reports what it copied" {
    var buf: [16]u8 = undefined;
    const count = copy(&buf, "abc");

    try std.testing.expectEqual(@as(usize, 3), count);
    try std.testing.expectEqualStrings("abc", buf[0..count]);
}

