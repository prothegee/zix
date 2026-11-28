//! ZIX Http3 quic ShortHeader
//!
//! ### file: src/zix/udp/http3/quic/ShortHeader.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A version-1 QUIC short header (1-RTT) packet split into its fields (RFC 9000
//! 17.3).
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

/// The latency spin bit.
spin_bit: bool,
/// The key phase bit, flips on every key update.
key_phase: bool,
/// Packet number length in bytes, 1 to 4.
pn_length: usize,
/// Destination Connection ID, a view into the datagram.
dcid: []const u8,
/// The bytes after the connection ID, still protected.
rest: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: ShortHeader, keeps every field" {
    const header: Self = .{
        .spin_bit = true,
        .key_phase = false,
        .pn_length = 4,
        .dcid = "abcdefgh",
        .rest = "x",
    };

    try std.testing.expect(header.spin_bit);
    try std.testing.expect(!header.key_phase);
    try std.testing.expectEqual(@as(usize, 4), header.pn_length);
    try std.testing.expectEqualStrings("abcdefgh", header.dcid);
    try std.testing.expectEqualStrings("x", header.rest);
}

