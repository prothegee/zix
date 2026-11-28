//! ZIX Http3 h3 GoawayTracker
//!
//! ### file: src/zix/udp/http3/h3/GoawayTracker.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Tracks received GOAWAY identifiers (RFC 9114 5.2): each MUST NOT exceed the
//! previous one.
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

/// The last received identifier, null before any.
last: ?u64 = null,

const Self = @This();

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// A GOAWAY identifier above the previous one: H3_ID_ERROR
    ZixHttp3_GoawayTracker_IdError,
};

/// Accept a GOAWAY identifier.
///
/// Param:
/// id - u64 (the received identifier)
///
/// Return:
/// - void
/// - Error.ZixHttp3_GoawayTracker_IdError when `id` is above the previous one
pub fn receive(self: *Self, id: u64) Error!void {
    if (self.last) |prev| {
        if (id > prev) return Error.ZixHttp3_GoawayTracker_IdError;
    }

    self.last = id;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 h3: GoawayTracker, equal or lower identifiers pass" {
    var goaway: Self = .{};
    try goaway.receive(100);
    try goaway.receive(60);
    try goaway.receive(60);

    try std.testing.expectEqual(@as(u64, 60), goaway.last.?);
}

test "zix http3 h3: GoawayTracker, a higher identifier is IdError" {
    var goaway: Self = .{};
    try goaway.receive(60);

    try std.testing.expectError(Error.ZixHttp3_GoawayTracker_IdError, goaway.receive(80));
}

