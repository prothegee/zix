//! ZIX Http1 served
//!
//! ### file: src/zix/tcp/http1/served.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What to do with a connection once the serve loop hands it back.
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

// --------------------------------------------------------- //
// Public:

pub const Served = enum {
    /// Keep-alive, and nothing of a next request arrived yet
    PARK,
    /// The connection ended, close it
    CLOSE,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const std = @import("std");

test "zix http1: served, has exactly two members" {
    try std.testing.expectEqual(@as(usize, 2), std.enums.values(Served).len);
}

