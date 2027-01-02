//! ZIX Webrtc ice check Check
//!
//! ### file: src/zix/udp/webrtc/ice/check/Check.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What a responder needs out of a connectivity check.
//!
//! ### note:
//!
//! - Borrows the request bytes, it copies nothing.
//! - tiebreaker is meaningless when role is null, and is left at 0 in that case.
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
const Role = @import("role.zig").Role;

// --------------------------------------------------------- //
// Fields:

/// USERNAME, still joined. Split it with credentials.splitUsername.
username: ?[]const u8 = null,
priority: ?u32 = null,
use_candidate: bool = false,
role: ?Role = null,
tiebreaker: u64 = 0,
/// Whether MESSAGE-INTEGRITY is present. Whether it verifies is a separate question, asked
/// with the key, and the two are separate because a missing attribute and a wrong MAC are
/// answered with different error codes.
has_integrity: bool = false,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc ice: Check, the default has no attribute" {
    const check: Self = .{};

    try std.testing.expect(check.username == null);
    try std.testing.expect(check.priority == null);
    try std.testing.expect(check.role == null);
    try std.testing.expect(!check.use_candidate);
    try std.testing.expect(!check.has_integrity);
}

test "zix webrtc ice: Check, priority 0 is not the same as no priority" {
    const check: Self = .{ .priority = 0 };

    try std.testing.expect(check.priority != null);
}

