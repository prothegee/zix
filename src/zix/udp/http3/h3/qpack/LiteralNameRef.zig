//! ZIX Http3 h3 qpack LiteralNameRef
//!
//! ### file: src/zix/udp/http3/h3/qpack/LiteralNameRef.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A decoded Literal Field Line with Name Reference (RFC 9204 4.5.4).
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

/// True for a static table name.
static: bool,
/// The name index.
name_index: u64,
/// The value bytes, a view into the input, Huffman coded when `huffman`.
value: []const u8,
/// True when the value is Huffman coded.
huffman: bool,
/// Bytes the line occupied, to walk a field section.
len: usize,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 h3 qpack: LiteralNameRef, keeps every field" {
    const line: Self = .{
        .static = true,
        .name_index = 0,
        .value = "example.com",
        .huffman = false,
        .len = 13,
    };

    try std.testing.expect(line.static);
    try std.testing.expectEqualStrings("example.com", line.value);
    try std.testing.expectEqual(@as(usize, 13), line.len);
}

