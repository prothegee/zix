//! ZIX Http3 h3 Field
//!
//! ### file: src/zix/udp/http3/h3/Field.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One decompressed HTTP/3 field line, the output of QPACK decode.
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

/// The field name, lowercase on the wire.
name: []const u8,
/// The field value.
value: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 h3: Field, keeps the name and the value" {
    const field: Self = .{
        .name = ":path",
        .value = "/",
    };

    try std.testing.expectEqualStrings(":path", field.name);
    try std.testing.expectEqualStrings("/", field.value);
}

