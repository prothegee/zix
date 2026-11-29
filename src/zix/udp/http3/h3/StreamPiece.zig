//! ZIX Http3 h3 StreamPiece
//!
//! ### file: src/zix/udp/http3/h3/StreamPiece.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One client request stream STREAM frame out of a payload: a request head, or a
//! continuation joined later.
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
const DecodedRequest = @import("DecodedRequest.zig");

// --------------------------------------------------------- //
// Fields:

/// The client bidi stream ID.
stream_id: u64,
/// Where the bytes sit in the stream. Non-zero means bytes came before.
offset: u64,
/// True when the frame ends the stream.
fin: bool,
/// The raw stream bytes, as HTTP/3 frames.
data: []const u8,
/// Set when the bytes start with a HEADERS frame this decode reads, null for a
/// continuation.
request: ?DecodedRequest,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 h3: StreamPiece, a continuation has no request" {
    const piece: Self = .{
        .stream_id = 0,
        .offset = 17,
        .fin = true,
        .data = "body",
        .request = null,
    };

    try std.testing.expect(piece.request == null);
    try std.testing.expectEqual(@as(u64, 17), piece.offset);
    try std.testing.expect(piece.fin);
}

