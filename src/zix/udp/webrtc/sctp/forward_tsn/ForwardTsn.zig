//! ZIX Webrtc sctp forward tsn ForwardTsn
//!
//! ### file: src/zix/udp/webrtc/sctp/forward_tsn/ForwardTsn.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A parsed FORWARD TSN, borrowing the chunk value it was read from.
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
const StreamEntry = @import("StreamEntry.zig");
const forward_tsn = @import("../forward_tsn.zig");

// --------------------------------------------------------- //
// Fields:

/// Everything up to and including this TSN counts as received.
new_cumulative_tsn: u32,
/// The stream entry list, still packed.
entries: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// How many streams are named.
///
/// Return:
/// - usize
pub fn entryCount(self: Self) usize {
    return self.entries.len / forward_tsn.ENTRY_LEN;
}

/// One stream entry by position.
///
/// Param:
/// index - usize
///
/// Return:
/// - ?StreamEntry, null past the end of the list
pub fn entry(self: Self, index: usize) ?StreamEntry {
    if (index >= self.entryCount()) return null;

    const at = index * forward_tsn.ENTRY_LEN;

    return .{
        .stream_identifier = std.mem.readInt(u16, self.entries[at..][0..2], .big),
        .stream_sequence = std.mem.readInt(u16, self.entries[at + 2 ..][0..2], .big),
    };
}

/// The sequence a given stream was skipped to.
///
/// Param:
/// stream_identifier - u16
///
/// Return:
/// - ?u16, null when the stream is not named
pub fn sequenceFor(self: Self, stream_identifier: u16) ?u16 {
    var index: usize = 0;

    while (self.entry(index)) |item| : (index += 1) {
        if (item.stream_identifier == stream_identifier) return item.stream_sequence;
    }

    return null;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: ForwardTsn, reads each stream entry" {
    const forward: Self = .{
        .new_cumulative_tsn = 10,
        .entries = &.{ 0, 1, 0, 5, 0, 2, 0, 6 },
    };

    try std.testing.expectEqual(@as(usize, 2), forward.entryCount());
    try std.testing.expectEqual(@as(u16, 1), forward.entry(0).?.stream_identifier);
    try std.testing.expectEqual(@as(?u16, 6), forward.sequenceFor(2));
}

test "zix webrtc sctp: ForwardTsn, a stream that is not named has no sequence" {
    const forward: Self = .{
        .new_cumulative_tsn = 10,
        .entries = "",
    };

    try std.testing.expect(forward.entry(0) == null);
    try std.testing.expect(forward.sequenceFor(0) == null);
}

