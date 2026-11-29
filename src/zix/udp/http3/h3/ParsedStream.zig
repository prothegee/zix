//! ZIX Http3 h3 ParsedStream
//!
//! ### file: src/zix/udp/http3/h3/ParsedStream.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One parsed QUIC STREAM frame (RFC 9000 19.8): the stream ID, the bytes, the
//! offset, FIN, and how much of the payload it used.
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

/// The stream ID.
id: u64,
/// The stream bytes, a view into the payload.
data: []const u8,
/// Bytes the frame took from the payload.
consumed: usize,
/// Where `data` starts in the stream, 0 for the stream start.
offset: u64 = 0,
/// True when the frame ends the stream.
fin: bool = false,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 h3: ParsedStream, defaults to offset 0 without FIN" {
    const stream: Self = .{
        .id = 0,
        .data = "20",
        .consumed = 5,
    };

    try std.testing.expectEqual(@as(u64, 0), stream.offset);
    try std.testing.expect(!stream.fin);
    try std.testing.expectEqual(@as(usize, 5), stream.consumed);
}

