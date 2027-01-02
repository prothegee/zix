//! ZIX Webrtc sctp error cause Cause
//!
//! ### file: src/zix/udp/webrtc/sctp/error_cause/Cause.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One cause, borrowing the bytes it was read from.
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
const Code = @import("code.zig").Code;

// --------------------------------------------------------- //
// Fields:

code: Code,
/// Cause-specific information, which several codes leave empty.
value: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// How stale a cookie was, in microseconds, for a STALE_COOKIE cause.
///
/// Return:
/// - ?u32, null if this is another code or the value is the wrong size
pub fn staleness(self: Self) ?u32 {
    if (self.code != .STALE_COOKIE) return null;
    if (self.value.len != 4) return null;

    return std.mem.readInt(u32, self.value[0..4], .big);
}

/// Which stream was rejected, for an INVALID_STREAM_IDENTIFIER cause.
///
/// Return:
/// - ?u16, null if this is another code or the value is the wrong size
pub fn streamIdentifier(self: Self) ?u16 {
    if (self.code != .INVALID_STREAM_IDENTIFIER) return null;
    if (self.value.len != 4) return null;

    return std.mem.readInt(u16, self.value[0..2], .big);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: Cause, staleness reads a stale cookie" {
    const cause: Self = .{
        .code = .STALE_COOKIE,
        .value = &.{ 0, 0, 1, 0 },
    };

    try std.testing.expectEqual(@as(?u32, 256), cause.staleness());
    try std.testing.expectEqual(@as(?u16, null), cause.streamIdentifier());
}

test "zix webrtc sctp: Cause, streamIdentifier reads a rejected stream" {
    const cause: Self = .{
        .code = .INVALID_STREAM_IDENTIFIER,
        .value = &.{ 0, 9, 0, 0 },
    };

    try std.testing.expectEqual(@as(?u16, 9), cause.streamIdentifier());
    try std.testing.expectEqual(@as(?u32, null), cause.staleness());
}

test "zix webrtc sctp: Cause, a value of the wrong size reads as null" {
    const stale: Self = .{
        .code = .STALE_COOKIE,
        .value = &.{ 0, 0, 1 },
    };
    const stream: Self = .{
        .code = .INVALID_STREAM_IDENTIFIER,
        .value = &.{ 0, 9 },
    };

    try std.testing.expect(stale.staleness() == null);
    try std.testing.expect(stream.streamIdentifier() == null);
}

