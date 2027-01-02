//! ZIX Webrtc sctp sack GapAckBlock
//!
//! ### file: src/zix/udp/webrtc/sctp/sack/GapAckBlock.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One run of TSNs that arrived after a hole.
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
const serial = @import("../serial.zig");

// --------------------------------------------------------- //
// Fields:

/// Offset from the cumulative TSN ack to the first TSN in the run.
start: u16,
/// Offset from the cumulative TSN ack to the last TSN in the run.
end: u16,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// The first TSN this block acknowledges.
///
/// Param:
/// cumulative_tsn_ack - u32 (from the SACK this block came in)
///
/// Return:
/// - u32
pub fn firstTsn(self: Self, cumulative_tsn_ack: u32) u32 {
    return serial.Tsn.advance(cumulative_tsn_ack, self.start);
}

/// The last TSN this block acknowledges.
///
/// Param:
/// cumulative_tsn_ack - u32 (from the SACK this block came in)
///
/// Return:
/// - u32
pub fn lastTsn(self: Self, cumulative_tsn_ack: u32) u32 {
    return serial.Tsn.advance(cumulative_tsn_ack, self.end);
}

/// Whether a TSN falls inside this block.
///
/// Param:
/// cumulative_tsn_ack - u32 (from the SACK this block came in)
/// tsn - u32
///
/// Return:
/// - bool
pub fn covers(self: Self, cumulative_tsn_ack: u32, tsn: u32) bool {
    const offset = serial.Tsn.distance(cumulative_tsn_ack, tsn);

    return offset >= self.start and offset <= self.end;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: sack block, a covered TSN inside a long run is found" {
    const block: Self = .{
        .start = 3,
        .end = 9,
    };

    try std.testing.expect(block.covers(100, 103));
    try std.testing.expect(block.covers(100, 109));
    try std.testing.expect(!block.covers(100, 102));
    try std.testing.expect(!block.covers(100, 110));
}

