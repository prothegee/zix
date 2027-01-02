//! ZIX Webrtc sctp data Data
//!
//! ### file: src/zix/udp/webrtc/sctp/data/Data.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One DATA chunk, borrowing the payload it was read from.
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
const data = @import("../data.zig");

// --------------------------------------------------------- //
// Fields:

tsn: u32,
stream_identifier: u16,
/// Meaningless, and left at zero, when `unordered` is set.
stream_sequence: u16 = 0,
/// Chosen by the application. SCTP passes it through untouched.
payload_protocol: u32 = 0,
/// Deliver as soon as it is reassembled, without waiting for earlier stream sequences.
unordered: bool = false,
/// First piece of a message, or the whole of one.
beginning: bool = true,
/// Last piece of a message, or the whole of one.
ending: bool = true,
/// The sender wants the SACK back without delay (RFC 7053).
immediate_sack: bool = false,
/// At least one byte.
payload: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Whether this chunk is a complete message on its own.
///
/// Return:
/// - bool
pub fn isWhole(self: Self) bool {
    return self.beginning and self.ending;
}

/// Whether this chunk is one piece of a message split across several.
///
/// Return:
/// - bool
pub fn isFragment(self: Self) bool {
    return !self.isWhole();
}

/// The flags byte for this chunk.
///
/// Return:
/// - u8
pub fn flags(self: Self) u8 {
    var bits: u8 = 0;

    if (self.ending) bits |= data.FLAG_ENDING;
    if (self.beginning) bits |= data.FLAG_BEGINNING;
    if (self.unordered) bits |= data.FLAG_UNORDERED;
    if (self.immediate_sack) bits |= data.FLAG_IMMEDIATE;

    return bits;
}

/// Size of the chunk value this chunk would write.
///
/// Return:
/// - usize
pub fn valueLen(self: Self) usize {
    return data.FIXED_LEN + self.payload.len;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const sample: Self = .{
    .tsn = 0x0000ABCD,
    .stream_identifier = 3,
    .stream_sequence = 9,
    .payload_protocol = 53,
    .payload = "hello",
};

test "zix webrtc sctp: data flags, a whole message sets both fragment bits" {
    try std.testing.expectEqual(data.FLAG_BEGINNING | data.FLAG_ENDING, sample.flags());
}

test "zix webrtc sctp: data flags, the three fragment positions each have their own pattern" {
    var first = sample;
    first.ending = false;

    var middle = sample;
    middle.beginning = false;
    middle.ending = false;

    var last = sample;
    last.beginning = false;

    try std.testing.expectEqual(data.FLAG_BEGINNING, first.flags());
    try std.testing.expectEqual(@as(u8, 0), middle.flags());
    try std.testing.expectEqual(data.FLAG_ENDING, last.flags());

    try std.testing.expect(first.isFragment());
    try std.testing.expect(middle.isFragment());
    try std.testing.expect(last.isFragment());
}

test "zix webrtc sctp: data flags, unordered and immediate ride alongside the fragment bits" {
    var item = sample;
    item.unordered = true;
    item.immediate_sack = true;

    const expected = data.FLAG_BEGINNING | data.FLAG_ENDING | data.FLAG_UNORDERED |
        data.FLAG_IMMEDIATE;
    try std.testing.expectEqual(expected, item.flags());
}

