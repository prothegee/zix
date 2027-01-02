//! ZIX Webrtc media route Route
//!
//! ### file: src/zix/udp/webrtc/media/route/Route.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One source, as one receiver sees it.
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
const forward = @import("../forward.zig");
const rtp = @import("../rtp.zig");

// --------------------------------------------------------- //
// Fields:

/// The identifier the source sends under.
source_ssrc: u32,
/// How that source's numbering is presented to this receiver.
mapping: forward.Mapping,
/// The last numbers this route put on the wire, for a switch and for a retransmission.
last_sequence: u16 = 0,
last_timestamp: u32 = 0,
/// False until the first packet, so the two fields above are not read as real numbers.
started: bool = false,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Record what a forwarded packet carried.
///
/// Param:
/// header - rtp.Header (the source's own header, before the mapping is applied)
///
/// Return:
/// - void
pub fn sent(self: *Self, header: rtp.Header) void {
    const sequence = self.mapping.sequenceFor(header.sequence);

    // A late packet does not move the route back: a switch continues after the newest number.
    if (self.started and sequence -% self.last_sequence > std.math.maxInt(i16)) return;

    self.last_sequence = sequence;
    self.last_timestamp = self.mapping.timestampFor(header.timestamp);
    self.started = true;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testHeader(sequence: u16, timestamp: u32) rtp.Header {
    return .{
        .has_padding = false,
        .has_extension = false,
        .csrc_count = 0,
        .marker = false,
        .payload_type = 96,
        .sequence = sequence,
        .timestamp = timestamp,
        .ssrc = 1,
    };
}

test "zix webrtc media: Route, a new route has sent nothing" {
    const route: Self = .{
        .source_ssrc = 1,
        .mapping = .{ .ssrc = 1 },
    };

    try std.testing.expect(!route.started);
}

test "zix webrtc media: Route, sent records the numbers after the mapping" {
    var route: Self = .{
        .source_ssrc = 1,
        .mapping = .{
            .ssrc = 9,
            .sequence_offset = 10,
            .timestamp_offset = 100,
        },
    };
    route.sent(testHeader(5, 50));

    try std.testing.expect(route.started);
    try std.testing.expectEqual(@as(u16, 15), route.last_sequence);
    try std.testing.expectEqual(@as(u32, 150), route.last_timestamp);
}

test "zix webrtc media: Route, sent keeps the newest numbers after a late packet" {
    var route: Self = .{
        .source_ssrc = 1,
        .mapping = .{ .ssrc = 1 },
    };
    route.sent(testHeader(10, 1000));
    route.sent(testHeader(9, 900));

    try std.testing.expectEqual(@as(u16, 10), route.last_sequence);
    try std.testing.expectEqual(@as(u32, 1000), route.last_timestamp);
}

test "zix webrtc media: Route, sent wraps the sequence past 65535" {
    var route: Self = .{
        .source_ssrc = 1,
        .mapping = .{
            .ssrc = 9,
            .sequence_offset = 1,
        },
    };
    route.sent(testHeader(65535, 0));

    try std.testing.expectEqual(@as(u16, 0), route.last_sequence);
}

