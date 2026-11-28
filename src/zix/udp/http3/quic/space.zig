//! ZIX Http3 quic space
//!
//! ### file: src/zix/udp/http3/quic/space.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The version-1 packet number spaces, named by the packet type that carries them
//! (RFC 9000 12.5).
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

/// One packet number space. The member names follow the old public surface.
pub const Space = enum {
    initial,
    handshake,
    zero_rtt,
    one_rtt,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: space, has the four version-1 spaces" {
    try std.testing.expectEqual(@as(usize, 4), @typeInfo(Space).@"enum".field_names.len);
}

test "zix http3 quic: space, keeps the RFC 9000 12.5 order" {
    try std.testing.expectEqual(@as(u2, 0), @backingInt(Space.initial));
    try std.testing.expectEqual(@as(u2, 3), @backingInt(Space.one_rtt));
}

