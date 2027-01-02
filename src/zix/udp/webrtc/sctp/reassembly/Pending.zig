//! ZIX Webrtc sctp reassembly Pending
//!
//! ### file: src/zix/udp/webrtc/sctp/reassembly/Pending.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One chunk held until the TSNs in front of it arrive.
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

tsn: u32,
stream_identifier: u16,
stream_sequence: u16,
payload_protocol: u32,
unordered: bool,
beginning: bool,
ending: bool,
/// Owned copy, freed when the chunk is delivered or dropped.
payload: []u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testPending(beginning: bool, ending: bool, payload: []u8) Self {
    return .{
        .tsn = 1,
        .stream_identifier = 1,
        .stream_sequence = 0,
        .payload_protocol = 51,
        .unordered = false,
        .beginning = beginning,
        .ending = ending,
        .payload = payload,
    };
}

test "zix webrtc sctp: Pending, a message in one chunk begins and ends" {
    var bytes = "abc".*;
    const pending = testPending(true, true, &bytes);

    try std.testing.expect(pending.beginning and pending.ending);
    try std.testing.expectEqualStrings("abc", pending.payload);
}

test "zix webrtc sctp: Pending, a middle fragment neither begins nor ends" {
    var bytes = "b".*;
    const pending = testPending(false, false, &bytes);

    try std.testing.expect(!pending.beginning and !pending.ending);
}

