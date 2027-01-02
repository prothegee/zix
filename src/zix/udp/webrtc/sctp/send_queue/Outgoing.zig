//! ZIX Webrtc sctp send queue Outgoing
//!
//! ### file: src/zix/udp/webrtc/sctp/send_queue/Outgoing.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What the caller hands in to be sent.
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

// --------------------------------------------------------- //
// Fields:

stream_identifier: u16,
/// Assigned by whatever owns the stream. Ignored when `unordered` is set.
stream_sequence: u16 = 0,
payload_protocol: u32 = 0,
unordered: bool = false,
beginning: bool = true,
ending: bool = true,
payload: []const u8,
reliability: Reliability = .{},

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: Outgoing, the default is one whole ordered message" {
    const outgoing: Self = .{
        .stream_identifier = 1,
        .payload = "abc",
    };

    try std.testing.expect(outgoing.beginning and outgoing.ending);
    try std.testing.expect(!outgoing.unordered);
}

test "zix webrtc sctp: Outgoing, an empty payload is not checked here" {
    const outgoing: Self = .{
        .stream_identifier = 0,
        .payload = "",
    };

    try std.testing.expectEqual(@as(usize, 0), outgoing.payload.len);
}

