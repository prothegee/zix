//! ZIX Http3 h3 role
//!
//! ### file: src/zix/udp/http3/h3/role.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Which side of an HTTP/3 connection an endpoint is (RFC 9114 7.2.7).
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

/// One connection side.
pub const Role = enum {
    client,
    server,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 h3: role, has the two sides" {
    try std.testing.expectEqual(@as(usize, 2), @typeInfo(Role).@"enum".field_names.len);
}

test "zix http3 h3: role, client is the first side" {
    try std.testing.expectEqual(@as(u1, 0), @backingInt(Role.client));
}

