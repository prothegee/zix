//! ZIX Http3 h3 qpack DynEntry
//!
//! ### file: src/zix/udp/http3/h3/qpack/DynEntry.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One QPACK dynamic table entry (RFC 9204 3.2).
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

/// The entry name.
name: []const u8,
/// The entry value.
value: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 h3 qpack: DynEntry, keeps the name and the value" {
    const entry: Self = .{
        .name = "foo",
        .value = "bar",
    };

    try std.testing.expectEqualStrings("foo", entry.name);
    try std.testing.expectEqualStrings("bar", entry.value);
}

