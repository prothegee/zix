//! ZIX Webrtc sctp chunk Chunk
//!
//! ### file: src/zix/udp/webrtc/sctp/chunk/Chunk.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One chunk, borrowed from the region it was read out of.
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
const Type = @import("type.zig").Type;

// --------------------------------------------------------- //
// Fields:

kind: Type,
flags: u8,
/// Everything after the 4-byte header, padding excluded.
value: []const u8,
/// Where this chunk's header starts inside the region, for callers that need to re-frame it.
offset: usize,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: Chunk, keeps the flags beside the type" {
    const chunk: Self = .{
        .kind = .DATA,
        .flags = 0x03,
        .value = "abc",
        .offset = 12,
    };

    try std.testing.expectEqual(Type.DATA, chunk.kind);
    try std.testing.expectEqual(@as(u8, 3), chunk.flags);
}

test "zix webrtc sctp: Chunk, a bare header has an empty value" {
    const chunk: Self = .{
        .kind = .COOKIE_ACK,
        .flags = 0,
        .value = "",
        .offset = 0,
    };

    try std.testing.expectEqual(@as(usize, 0), chunk.value.len);
}

