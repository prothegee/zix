//! ZIX Webrtc sctp error cause Iterator
//!
//! ### file: src/zix/udp/webrtc/sctp/error_cause/Iterator.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Walks the causes of a validated region.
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
const Cause = @import("Cause.zig");
const error_cause = @import("../error_cause.zig");
const parameter = @import("../parameter.zig");

// --------------------------------------------------------- //
// Fields:

inner: parameter.Iterator,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Start walking a region `validate` has accepted.
///
/// Param:
/// region - []const u8
///
/// Return:
/// - Iterator
pub fn begin(region: []const u8) Self {
    return .{ .inner = .{ .region = region } };
}

/// The next cause, or null at the end of the region.
///
/// Return:
/// - ?Cause
pub fn next(self: *Self) ?Cause {
    const item = self.inner.next() orelse return null;

    return .{
        .code = @fromBackingInt(@intCast(@backingInt(item.kind))),
        .value = item.value,
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: error cause read, an unknown code still comes back as a number" {
    var buf: [16]u8 = undefined;
    const written = try error_cause.write(&buf, @fromBackingInt(@intCast(0x4321)), "future");

    try error_cause.validate(written);

    var iterator = Self.begin(written);
    const cause = iterator.next().?;

    try std.testing.expectEqual(@as(u16, 0x4321), @backingInt(cause.code));
    try std.testing.expectEqualStrings("future", cause.value);
}

