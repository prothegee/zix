//! ZIX Webrtc sctp forward tsn StreamEntry
//!
//! ### file: src/zix/udp/webrtc/sctp/forward_tsn/StreamEntry.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One ordered stream and the sequence it was skipped to.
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
/// The largest stream sequence number being skipped on that stream.
stream_sequence: u16,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: StreamEntry, equal entries compare equal" {
    const first: Self = .{
        .stream_identifier = 1,
        .stream_sequence = 2,
    };
    const second: Self = .{
        .stream_identifier = 1,
        .stream_sequence = 2,
    };

    try std.testing.expectEqual(first, second);
}

test "zix webrtc sctp: StreamEntry, both numbers at their largest are kept" {
    const entry: Self = .{
        .stream_identifier = std.math.maxInt(u16),
        .stream_sequence = std.math.maxInt(u16),
    };

    try std.testing.expectEqual(entry.stream_identifier, entry.stream_sequence);
}

