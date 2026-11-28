//! ZIX Http3 quic stream type
//!
//! ### file: src/zix/udp/http3/quic/stream_type.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The four stream types from the two low bits of a stream ID (RFC 9000 2.1, Table
//! 1).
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

/// One stream type. The tag value equals the two low bits of the ID.
pub const StreamType = enum {
    client_bidi,
    server_bidi,
    client_uni,
    server_uni,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: stream type, has the four RFC 9000 Table 1 types" {
    try std.testing.expectEqual(@as(usize, 4), @typeInfo(StreamType).@"enum".field_names.len);
}

test "zix http3 quic: stream type, the tag is the two low ID bits" {
    try std.testing.expectEqual(@as(u2, 0x02), @backingInt(StreamType.client_uni));
    try std.testing.expectEqual(@as(u2, 0x03), @backingInt(StreamType.server_uni));
}

