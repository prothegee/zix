//! ZIX Webrtc sctp reassembly Message
//!
//! ### file: src/zix/udp/webrtc/sctp/reassembly/Message.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One complete user message.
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
/// Meaningless when `unordered` is set.
stream_sequence: u16,
payload_protocol: u32,
unordered: bool,
/// Borrowed. Valid until the next call on the reassembler that produced it.
payload: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: reassembly Message, borrows its payload" {
    const bytes = "whole";
    const message: Self = .{
        .stream_identifier = 1,
        .stream_sequence = 0,
        .payload_protocol = 51,
        .unordered = false,
        .payload = bytes,
    };

    try std.testing.expect(message.payload.ptr == bytes.ptr);
}

test "zix webrtc sctp: reassembly Message, an unordered message still has its stream" {
    const message: Self = .{
        .stream_identifier = 65535,
        .stream_sequence = 0,
        .payload_protocol = 0,
        .unordered = true,
        .payload = "",
    };

    try std.testing.expect(message.unordered);
    try std.testing.expectEqual(@as(u16, 65535), message.stream_identifier);
}

