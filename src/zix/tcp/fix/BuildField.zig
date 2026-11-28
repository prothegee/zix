//! ZIX fix BuildField
//!
//! ### file: src/zix/tcp/fix/BuildField.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One body field handed to buildMessage, written after the standard header.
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
const Tag = @import("tag.zig").Tag;

// --------------------------------------------------------- //
// Fields:

/// Tag number written left of `=`.
tag: Tag,
/// Bytes written right of `=`. Must not hold an SOH.
value: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix fix: BuildField, keeps tag and value" {
    const field: Self = .{
        .tag = .ClOrdID,
        .value = "ORD-1",
    };

    try std.testing.expectEqual(Tag.ClOrdID, field.tag);
    try std.testing.expectEqualStrings("ORD-1", field.value);
}

test "zix fix: BuildField, accepts an empty value" {
    const field: Self = .{
        .tag = .Text,
        .value = "",
    };

    try std.testing.expectEqual(@as(usize, 0), field.value.len);
}

