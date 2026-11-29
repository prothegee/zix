//! ZIX Http3 PathParam
//!
//! ### file: src/zix/udp/http3/PathParam.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One path parameter captured by a PARAM route, e.g. `:id` to "alice".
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

// --------------------------------------------------------- //
// Fields:

/// Param name without the leading ":".
name: []const u8,
/// Matched segment, a slice of the request path.
value: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3: PathParam, holds a name and value" {
    const param: Self = .{
        .name = "id",
        .value = "42",
    };

    try std.testing.expectEqualStrings("id", param.name);
    try std.testing.expectEqualStrings("42", param.value);
}

test "zix http3: PathParam, accepts an empty value" {
    const param: Self = .{
        .name = "slug",
        .value = "",
    };

    try std.testing.expectEqual(@as(usize, 0), param.value.len);
}

