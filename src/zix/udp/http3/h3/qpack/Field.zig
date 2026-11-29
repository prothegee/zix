//! ZIX Http3 h3 qpack Field
//!
//! ### file: src/zix/udp/http3/h3/qpack/Field.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One QPACK field line: a name and a value (RFC 9204 Appendix A entries and
//! decoded lines).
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

/// The field name.
name: []const u8,
/// The field value.
value: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 h3 qpack: Field, keeps the name and the value" {
    const field: Self = .{
        .name = ":method",
        .value = "GET",
    };

    try std.testing.expectEqualStrings(":method", field.name);
    try std.testing.expectEqualStrings("GET", field.value);
}

