//! ZIX Http3 h3 MaxPushIdTracker
//!
//! ### file: src/zix/udp/http3/h3/MaxPushIdTracker.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Tracks the push limit MAX_PUSH_ID sets (RFC 9114 7.2.7): the value only grows.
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

/// The current limit, null before any MAX_PUSH_ID.
current: ?u64 = null,

const Self = @This();

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// A MAX_PUSH_ID below the current one: H3_ID_ERROR
    ZixHttp3_MaxPushIdTracker_IdError,
};

/// Accept a MAX_PUSH_ID value.
///
/// Param:
/// id - u64 (the received limit)
///
/// Return:
/// - void
/// - Error.ZixHttp3_MaxPushIdTracker_IdError when `id` is below the current one
pub fn update(self: *Self, id: u64) Error!void {
    if (self.current) |prev| {
        if (id < prev) return Error.ZixHttp3_MaxPushIdTracker_IdError;
    }

    self.current = id;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 h3: MaxPushIdTracker, a growing limit passes" {
    var max_push: Self = .{};
    try max_push.update(10);
    try max_push.update(20);

    try std.testing.expectEqual(@as(u64, 20), max_push.current.?);
}

test "zix http3 h3: MaxPushIdTracker, a lower limit is IdError" {
    var max_push: Self = .{};
    try max_push.update(20);

    try std.testing.expectError(Error.ZixHttp3_MaxPushIdTracker_IdError, max_push.update(5));
}

