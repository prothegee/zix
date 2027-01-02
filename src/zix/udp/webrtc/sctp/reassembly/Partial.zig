//! ZIX Webrtc sctp reassembly Partial
//!
//! ### file: src/zix/udp/webrtc/sctp/reassembly/Partial.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What is known about the message currently being assembled.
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

stream_identifier: u16,
stream_sequence: u16,
payload_protocol: u32,
unordered: bool,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: Partial, two pieces of one message compare equal" {
    const first: Self = .{
        .stream_identifier = 1,
        .stream_sequence = 2,
        .payload_protocol = 51,
        .unordered = false,
    };

    try std.testing.expectEqual(first, first);
}

test "zix webrtc sctp: Partial, an unordered piece differs from an ordered one" {
    const ordered: Self = .{
        .stream_identifier = 1,
        .stream_sequence = 0,
        .payload_protocol = 51,
        .unordered = false,
    };
    var unordered = ordered;
    unordered.unordered = true;

    try std.testing.expect(!std.meta.eql(ordered, unordered));
}

