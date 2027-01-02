//! ZIX Webrtc sctp sack Sack
//!
//! ### file: src/zix/udp/webrtc/sctp/sack/Sack.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A parsed SACK, borrowing the chunk value it was read from.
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
const sack = @import("../sack.zig");
const serial = @import("../serial.zig");

// --------------------------------------------------------- //
// Fields:

cumulative_tsn_ack: u32,
/// Receive buffer the sender of this SACK has left, in bytes.
advertised_rwnd: u32,
gap_block_count: u16,
duplicate_count: u16,
/// The gap block list, still packed.
blocks: []const u8,
/// The duplicate TSN list, still packed.
duplicates: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// One gap block by position.
///
/// Param:
/// index - usize
///
/// Return:
/// - ?GapAckBlock, null past the end of the list
pub fn gapBlock(self: Self, index: usize) ?GapAckBlock {
    if (index >= self.gap_block_count) return null;

    const at = index * sack.GAP_BLOCK_LEN;

    return .{
        .start = std.mem.readInt(u16, self.blocks[at..][0..2], .big),
        .end = std.mem.readInt(u16, self.blocks[at + 2 ..][0..2], .big),
    };
}

/// One duplicate TSN by position.
///
/// Param:
/// index - usize
///
/// Return:
/// - ?u32, null past the end of the list
pub fn duplicate(self: Self, index: usize) ?u32 {
    if (index >= self.duplicate_count) return null;

    const at = index * sack.DUPLICATE_LEN;

    return std.mem.readInt(u32, self.duplicates[at..][0..4], .big);
}

/// The highest TSN this SACK acknowledges, block list included.
///
/// Note:
/// - Equal to the cumulative TSN ack when there are no blocks.
///
/// Return:
/// - u32
pub fn highestTsnAcked(self: Self) u32 {
    const last = self.gapBlock(self.gap_block_count -| 1) orelse return self.cumulative_tsn_ack;

    return last.lastTsn(self.cumulative_tsn_ack);
}

/// Whether a TSN is acknowledged by this SACK, cumulatively or through a block.
///
/// Param:
/// tsn - u32
///
/// Return:
/// - bool
pub fn acknowledges(self: Self, tsn: u32) bool {
    if (serial.Tsn.lessOrEqual(tsn, self.cumulative_tsn_ack)) return true;

    var index: usize = 0;
    while (self.gapBlock(index)) |block| : (index += 1) {
        if (block.covers(self.cumulative_tsn_ack, tsn)) return true;
    }

    return false;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

/// Cumulative tsn 100, one gap block over 102 and 103, and 99 received twice.
const TEST_SACK: Self = .{
    .cumulative_tsn_ack = 100,
    .advertised_rwnd = 1000,
    .gap_block_count = 1,
    .duplicate_count = 1,
    .blocks = &.{ 0, 2, 0, 3 },
    .duplicates = &.{ 0, 0, 0, 99 },
};

test "zix webrtc sctp: Sack, reads its block and its duplicate" {
    try std.testing.expectEqual(@as(u16, 2), TEST_SACK.gapBlock(0).?.start);
    try std.testing.expectEqual(@as(?u32, 99), TEST_SACK.duplicate(0));
    try std.testing.expect(TEST_SACK.gapBlock(1) == null);
    try std.testing.expect(TEST_SACK.duplicate(1) == null);
}

test "zix webrtc sctp: Sack, acknowledges everything but the hole" {
    try std.testing.expect(TEST_SACK.acknowledges(100));
    try std.testing.expect(!TEST_SACK.acknowledges(101));
    try std.testing.expect(TEST_SACK.acknowledges(102));
    try std.testing.expect(TEST_SACK.acknowledges(103));
    try std.testing.expect(!TEST_SACK.acknowledges(104));
}

test "zix webrtc sctp: Sack, highestTsnAcked without a block is the cumulative one" {
    var plain = TEST_SACK;
    plain.gap_block_count = 0;

    try std.testing.expectEqual(@as(u32, 103), TEST_SACK.highestTsnAcked());
    try std.testing.expectEqual(@as(u32, 100), plain.highestTsnAcked());
}

