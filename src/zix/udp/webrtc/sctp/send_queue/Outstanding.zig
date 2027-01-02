//! ZIX Webrtc sctp send queue Outstanding
//!
//! ### file: src/zix/udp/webrtc/sctp/send_queue/Outstanding.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One chunk being tracked.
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
const Reliability = @import("Reliability.zig");
const State = @import("state.zig").State;
const chunk = @import("../chunk.zig");
const data = @import("../data.zig");

// --------------------------------------------------------- //
// Fields:

tsn: u32,
stream_identifier: u16,
stream_sequence: u16,
payload_protocol: u32,
unordered: bool,
beginning: bool,
ending: bool,
/// Owned copy, freed when the chunk is dropped.
payload: []u8,
reliability: Reliability,
state: State,
/// When it last went out, on the caller's clock.
sent_ms: u64,
retransmits: u16,
/// Gap reports that passed over this chunk since it was last sent.
missing_reports: u8,
/// Whether a fast retransmit has already been spent on it.
fast_retransmitted: bool,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// What this chunk costs on the wire, chunk header and padding included.
///
/// Note:
/// - RFC 9260 7.2 counts the padding against the congestion window, so this is the number
///   the window is fed.
///
/// Return:
/// - usize
pub fn wireBytes(self: Self) usize {
    return chunk.paddedLen(chunk.HEADER_LEN + data.FIXED_LEN + self.payload.len);
}

/// The chunk as it goes on the wire.
///
/// Return:
/// - data.Data borrowing this chunk's payload
pub fn asData(self: Self) data.Data {
    return .{
        .tsn = self.tsn,
        .stream_identifier = self.stream_identifier,
        .stream_sequence = self.stream_sequence,
        .payload_protocol = self.payload_protocol,
        .unordered = self.unordered,
        .beginning = self.beginning,
        .ending = self.ending,
        .payload = self.payload,
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testOutstanding(payload: []u8) Self {
    return .{
        .tsn = 7,
        .stream_identifier = 1,
        .stream_sequence = 2,
        .payload_protocol = 51,
        .unordered = false,
        .beginning = true,
        .ending = true,
        .payload = payload,
        .reliability = .{},
        .state = .QUEUED,
        .sent_ms = 0,
        .retransmits = 0,
        .missing_reports = 0,
        .fast_retransmitted = false,
    };
}

test "zix webrtc sctp: Outstanding, wireBytes counts the header and the padding" {
    var one = "a".*;
    var four = "abcd".*;

    try std.testing.expectEqual(@as(usize, 20), testOutstanding(&one).wireBytes());
    try std.testing.expectEqual(@as(usize, 20), testOutstanding(&four).wireBytes());
}

test "zix webrtc sctp: Outstanding, wireBytes of 5 bytes pads to the next word" {
    var five = "abcde".*;

    try std.testing.expectEqual(@as(usize, 24), testOutstanding(&five).wireBytes());
}

test "zix webrtc sctp: Outstanding, asData borrows the payload" {
    var bytes = "abc".*;
    const item = testOutstanding(&bytes).asData();

    try std.testing.expectEqual(@as(u32, 7), item.tsn);
    try std.testing.expect(item.payload.ptr == &bytes);
}

