//! ZIX Http3 quic LongHeader
//!
//! ### file: src/zix/udp/http3/quic/LongHeader.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A version-1 QUIC long header packet split into its fields (RFC 9000 17.2).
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

/// Long Packet Type: 0 Initial, 1 0-RTT, 2 Handshake, 3 Retry.
packet_type: u2,
/// The QUIC version field, 1 for QUIC v1.
version: u32,
/// Destination Connection ID, a view into the datagram.
dcid: []const u8,
/// Source Connection ID, a view into the datagram.
scid: []const u8,
/// The bytes after the connection IDs, still protected.
rest: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: LongHeader, keeps every field" {
    const header: Self = .{
        .packet_type = 2,
        .version = 1,
        .dcid = "abcd",
        .scid = "ef",
        .rest = "x",
    };

    try std.testing.expectEqual(@as(u2, 2), header.packet_type);
    try std.testing.expectEqual(@as(u32, 1), header.version);
    try std.testing.expectEqualStrings("abcd", header.dcid);
    try std.testing.expectEqualStrings("ef", header.scid);
    try std.testing.expectEqualStrings("x", header.rest);
}

