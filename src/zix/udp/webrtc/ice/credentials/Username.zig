//! ZIX Webrtc ice credentials Username
//!
//! ### file: src/zix/udp/webrtc/ice/credentials/Username.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The two halves of a USERNAME attribute, named for the direction the check travels.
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

/// Ufrag of the peer the check was sent to.
destination_ufrag: []const u8,
/// Ufrag of the peer that sent it.
source_ufrag: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const credentials = @import("../credentials.zig");

test "zix webrtc ice: Username, the destination comes first on the wire" {
    const username: Self = try credentials.splitUsername("zixL:peer");

    try std.testing.expectEqualStrings("zixL", username.destination_ufrag);
    try std.testing.expectEqualStrings("peer", username.source_ufrag);
}

test "zix webrtc ice: Username, borrows both halves from the joined text" {
    const joined = "aaaa:bbbb";
    const username: Self = try credentials.splitUsername(joined);

    try std.testing.expect(username.destination_ufrag.ptr == joined.ptr);
    try std.testing.expect(username.source_ufrag.ptr == joined.ptr + 5);
}

