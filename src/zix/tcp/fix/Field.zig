//! ZIX fix Field
//!
//! ### file: src/zix/tcp/fix/Field.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One parsed `tag=value` field of a received FIX message.
//!
//! ### note:
//!
//! value borrows the receive buffer. It is valid only until that buffer moves
//! on to the next message.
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
const Tag = @import("tag.zig").Tag;

// --------------------------------------------------------- //
// Fields:

/// Tag number left of `=`.
tag: Tag,
/// Bytes right of `=`, up to the SOH.
value: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix fix: Field, keeps tag and value" {
    const field: Self = .{
        .tag = .Symbol,
        .value = "AAPL",
    };

    try std.testing.expectEqual(Tag.Symbol, field.tag);
    try std.testing.expectEqualStrings("AAPL", field.value);
}

test "zix fix: Field, accepts an unlisted tag" {
    const field: Self = .{
        .tag = @enumFromInt(9999),
        .value = "",
    };

    try std.testing.expectEqual(@as(u16, 9999), @intFromEnum(field.tag));
    try std.testing.expectEqual(@as(usize, 0), field.value.len);
}

