//! ZIX Http3 h3 qpack IndexedFieldLine
//!
//! ### file: src/zix/udp/http3/h3/qpack/IndexedFieldLine.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A decoded Indexed Field Line (RFC 9204 4.5.2): the table, the index, and the
//! bytes it took.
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

/// True for the static table, false for the dynamic one.
static: bool,
/// The table index.
index: u64,
/// Bytes the line occupied.
len: usize,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 h3 qpack: IndexedFieldLine, keeps every field" {
    const line: Self = .{
        .static = true,
        .index = 17,
        .len = 1,
    };

    try std.testing.expect(line.static);
    try std.testing.expectEqual(@as(u64, 17), line.index);
    try std.testing.expectEqual(@as(usize, 1), line.len);
}

