//! ZIX Webrtc sctp association Identity
//!
//! ### file: src/zix/udp/webrtc/sctp/association/Identity.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The random numbers an association needs at birth.
//!
//! ### note:
//!
//! - Taken from the caller rather than drawn here, so a test can pin them and a server can draw
//!   them from one source it controls.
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

/// This endpoint's initiate tag, which the peer echoes in every packet. Never zero.
tag: u32,
/// The first TSN this endpoint will use.
initial_tsn: u32,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: Identity, keeps the tag and the first tsn" {
    const identity: Self = .{
        .tag = 1,
        .initial_tsn = 2,
    };

    try std.testing.expectEqual(@as(u32, 1), identity.tag);
    try std.testing.expectEqual(@as(u32, 2), identity.initial_tsn);
}

test "zix webrtc sctp: Identity, a first tsn at the wrap is kept" {
    const identity: Self = .{
        .tag = std.math.maxInt(u32),
        .initial_tsn = std.math.maxInt(u32),
    };

    try std.testing.expectEqual(@as(u32, 0), identity.initial_tsn +% 1);
}

