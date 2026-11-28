//! ZIX Http3 quic endpoint
//!
//! ### file: src/zix/udp/http3/quic/endpoint.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Which side of a connection an endpoint is (RFC 9001 4.9.1). The Initial key
//! discard trigger differs by role.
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

/// The connection role.
pub const Endpoint = enum {
    client,
    server,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: endpoint, has the two roles" {
    try std.testing.expectEqual(@as(usize, 2), @typeInfo(Endpoint).@"enum".field_names.len);
}

test "zix http3 quic: endpoint, server is the second role" {
    try std.testing.expectEqual(@as(u1, 1), @backingInt(Endpoint.server));
}

