//! ZIX Http3 quic frame kind
//!
//! ### file: src/zix/udp/http3/quic/frame_kind.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The QUIC frames the engine decodes by value (RFC 9000 19): PADDING, PING,
//! CRYPTO, and STREAM.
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
// Public:

/// One parsed frame. ACK lives in flow.zig and the close frames in close.zig.
pub const Frame = union(enum) {
    /// A run of PADDING bytes (19.1), coalesced into one length.
    padding: usize,
    /// PING (19.2), no fields. A NEW_TOKEN frame is skipped as PING too.
    ping,
    /// CRYPTO (19.6): an offset and the carried handshake bytes.
    crypto: struct {
        offset: u64,
        data: []const u8,
    },
    /// STREAM (19.8): id, offset, the FIN marker, and the stream bytes.
    stream: struct {
        id: u64,
        offset: u64,
        fin: bool,
        data: []const u8,
    },
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: frame kind, a STREAM frame keeps its fields" {
    const frame: Frame = .{
        .stream = .{
            .id = 4,
            .offset = 8,
            .fin = true,
            .data = "ab",
        },
    };

    try std.testing.expectEqual(@as(u64, 4), frame.stream.id);
    try std.testing.expectEqual(@as(u64, 8), frame.stream.offset);
    try std.testing.expect(frame.stream.fin);
    try std.testing.expectEqualStrings("ab", frame.stream.data);
}

test "zix http3 quic: frame kind, PING carries no payload" {
    const frame: Frame = .ping;

    try std.testing.expect(frame == .ping);
}

