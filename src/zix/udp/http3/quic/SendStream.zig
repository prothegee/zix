//! ZIX Http3 quic SendStream
//!
//! ### file: src/zix/udp/http3/quic/SendStream.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One response body sent across several packets, resumed as the client extends
//! flow control (RFC 9000 4.1).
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
const ContentEncoding = @import("../content_encoding.zig").ContentEncoding;

// --------------------------------------------------------- //
// Fields:

/// True while the slot holds a stream.
active: bool = false,
/// The request stream the response goes out on.
stream_id: u64 = 0,
/// The HTTP status, for the rebuilt HEADERS prefix.
status: u16 = 200,
/// The body, a zero-copy slice that must outlive the stream.
body: []const u8 = "",
/// The coding of `body`, kept so every resumed packet's prefix carries it.
content_encoding: ContentEncoding = .identity,
/// Total stream length: the prefix plus the body.
content_len: usize = 0,
/// Stream offset sent so far. A loss rewinds it to resend a range.
sent: usize = 0,
/// Highest stream offset ever reached. Connection flow control charges
/// distinct offsets, so a retransmission is not charged twice.
high_water: usize = 0,
/// The client's per-stream limit, raised by MAX_STREAM_DATA.
stream_limit: u64 = 0,
/// Bytes sent and not yet acknowledged or dropped from loss tracking. The slot
/// retires only when the body is sent and this is 0.
unacked: usize = 0,
/// Static cache slot behind `body`, released when the stream retires. Null for
/// a handler body.
static_slot: ?u32 = null,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Whether every byte of the stream content went out (the FIN was sent).
///
/// Return:
/// - bool
pub fn complete(self: *const Self) bool {
    return self.sent >= self.content_len;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: SendStream, complete once every byte is sent" {
    var stream: Self = .{
        .active = true,
        .content_len = 10,
        .sent = 9,
    };
    try std.testing.expect(!stream.complete());

    stream.sent = 10;
    try std.testing.expect(stream.complete());
}

test "zix http3 quic: SendStream, an empty stream is complete" {
    const stream: Self = .{};

    try std.testing.expect(stream.complete());
    try std.testing.expect(stream.static_slot == null);
}

