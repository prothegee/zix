//! ZIX Webrtc sctp sack Fields
//!
//! ### file: src/zix/udp/webrtc/sctp/sack/Fields.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What goes into a SACK being built.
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
const GapAckBlock = @import("GapAckBlock.zig");

// --------------------------------------------------------- //
// Fields:

cumulative_tsn_ack: u32,
advertised_rwnd: u32,
/// Isolated runs received after the cumulative TSN, in increasing order.
gap_blocks: []const GapAckBlock = &.{},
/// TSNs received more than once since the last SACK, one entry per extra arrival.
duplicates: []const u32 = &.{},

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: sack Fields, no gap and no duplicate by default" {
    const fields: Self = .{
        .cumulative_tsn_ack = 1,
        .advertised_rwnd = 2,
    };

    try std.testing.expectEqual(@as(usize, 0), fields.gap_blocks.len);
    try std.testing.expectEqual(@as(usize, 0), fields.duplicates.len);
}

test "zix webrtc sctp: sack Fields, a closed window is kept" {
    const fields: Self = .{
        .cumulative_tsn_ack = 1,
        .advertised_rwnd = 0,
    };

    try std.testing.expectEqual(@as(u32, 0), fields.advertised_rwnd);
}

