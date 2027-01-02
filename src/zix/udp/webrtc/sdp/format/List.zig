//! ZIX Webrtc sdp format List
//!
//! ### file: src/zix/udp/webrtc/sdp/format/List.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Every payload type one section lists, in the order the `m=` line put them.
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
const Format = @import("Format.zig");
const format = @import("../format.zig");

// --------------------------------------------------------- //
// Fields:

entries: [format.MAX_FORMATS]Format,
len: usize,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// The entries as a slice.
///
/// Return:
/// - []const Format
pub fn slice(self: *const Self) []const Format {
    return self.entries[0..self.len];
}

/// One entry by payload type.
///
/// Param:
/// payload_type - u7
///
/// Return:
/// - ?Format
pub fn find(self: *const Self, payload_type: u7) ?Format {
    for (self.slice()) |entry| {
        if (entry.payload_type == payload_type) return entry;
    }

    return null;
}

/// How many entries are not retransmission streams.
///
/// Return:
/// - usize
pub fn codecCount(self: *const Self) usize {
    var count: usize = 0;
    for (self.slice()) |entry| {
        if (!entry.is_retransmission) count += 1;
    }

    return count;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testEntry(payload_type: u7, is_retransmission: bool) Format {
    return .{
        .payload_type = payload_type,
        .rtpmap_value = null,
        .mapping = null,
        .fmtp_value = null,
        .offers_nack = false,
        .offers_nack_pli = false,
        .is_retransmission = is_retransmission,
    };
}

test "zix webrtc sdp: format List, find reaches a listed type" {
    var list: Self = .{
        .entries = undefined,
        .len = 2,
    };
    list.entries[0] = testEntry(96, false);
    list.entries[1] = testEntry(97, true);

    try std.testing.expectEqual(@as(u7, 97), list.find(97).?.payload_type);
    try std.testing.expect(list.find(98) == null);
    try std.testing.expectEqual(@as(usize, 1), list.codecCount());
}

test "zix webrtc sdp: format List, entries past len are not read" {
    var list: Self = .{
        .entries = undefined,
        .len = 0,
    };
    list.entries[0] = testEntry(96, false);

    try std.testing.expect(list.find(96) == null);
    try std.testing.expectEqual(@as(usize, 0), list.slice().len);
    try std.testing.expectEqual(@as(usize, 0), list.codecCount());
}

