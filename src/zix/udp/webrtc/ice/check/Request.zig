//! ZIX Webrtc ice check Request
//!
//! ### file: src/zix/udp/webrtc/ice/check/Request.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Everything a connectivity check carries.
//!
//! ### note:
//!
//! - username is the joined form, `<destination ufrag>:<source ufrag>`. Build it with
//!   credentials.writeUsername.
//! - password is the destination peer's password, since that is the key the peer being asked
//!   will verify the check with.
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
const message = @import("../../stun/message.zig");

// --------------------------------------------------------- //
// Fields:

transaction_id: [message.TRANSACTION_ID_LEN]u8,
username: []const u8,
password: []const u8,
priority: u32,
role: Role,
tiebreaker: u64,
use_candidate: bool = false,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc ice: Request, does not nominate by default" {
    const request: Self = .{
        .transaction_id = @splat(1),
        .username = "zixL:peer",
        .password = "password",
        .priority = 1,
        .role = .CONTROLLING,
        .tiebreaker = 0,
    };

    try std.testing.expect(!request.use_candidate);
    try std.testing.expectEqual(Role.CONTROLLING, request.role);
}

test "zix webrtc ice: Request, the largest priority and tiebreaker are kept" {
    const request: Self = .{
        .transaction_id = @splat(0xFF),
        .username = "",
        .password = "",
        .priority = std.math.maxInt(u32),
        .role = .CONTROLLED,
        .tiebreaker = std.math.maxInt(u64),
    };

    try std.testing.expectEqual(@as(u32, 0xFFFF_FFFF), request.priority);
    try std.testing.expectEqual(@as(u64, std.math.maxInt(u64)), request.tiebreaker);
}

