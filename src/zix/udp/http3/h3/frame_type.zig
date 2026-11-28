//! ZIX Http3 h3 frame type
//!
//! ### file: src/zix/udp/http3/h3/frame_type.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The HTTP/3 frame types (RFC 9114 7.2). The values are sparse, 0x02 and 0x06 are
//! reserved.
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
// Public:

/// One frame type, the tag is the wire value.
pub const FrameType = enum(u64) {
    data = 0x00,
    headers = 0x01,
    cancel_push = 0x03,
    settings = 0x04,
    push_promise = 0x05,
    goaway = 0x07,
    max_push_id = 0x0d,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 h3: frame type, values follow RFC 9114 7.2" {
    try std.testing.expectEqual(@as(u64, 0x00), @backingInt(FrameType.data));
    try std.testing.expectEqual(@as(u64, 0x01), @backingInt(FrameType.headers));
    try std.testing.expectEqual(@as(u64, 0x04), @backingInt(FrameType.settings));
    try std.testing.expectEqual(@as(u64, 0x07), @backingInt(FrameType.goaway));
    try std.testing.expectEqual(@as(u64, 0x0d), @backingInt(FrameType.max_push_id));
}

test "zix http3 h3: frame type, has the seven RFC 9114 frames" {
    try std.testing.expectEqual(@as(usize, 7), @typeInfo(FrameType).@"enum".field_names.len);
}

