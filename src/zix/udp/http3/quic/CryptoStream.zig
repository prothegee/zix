//! ZIX Http3 quic CryptoStream
//!
//! ### file: src/zix/udp/http3/quic/CryptoStream.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One CRYPTO stream (RFC 9001 4, RFC 9000 19.6): reassembles offset addressed
//! handshake bytes of one encryption level into the contiguous prefix TLS may read.
//!
//! ### note:
//!
//! The old insert wrote peer offsets without a bounds check. The check here is the
//! fix, an over-long frame is refused before any write.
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

/// The handshake bytes by offset.
buf: [4096]u8 = undefined,
/// Which offsets hold a byte.
present: [4096]bool = @splat(false),

const Self = @This();

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// Bytes past the 4096-byte buffer: CRYPTO_BUFFER_EXCEEDED (RFC 9000 7.5)
    ZixHttp3_CryptoStream_CryptoBufferExceeded,
};

/// Insert a CRYPTO frame's data at its offset.
///
/// Note:
/// - Overlapping or duplicate bytes are rewritten in place, the data at an offset
///   MUST NOT change (RFC 9000 2.2).
/// - The offset and length come from the peer. Nothing is written when the end
///   is past the buffer.
///
/// Param:
/// offset - u64 (the CRYPTO frame offset)
/// data - []const u8 (the CRYPTO frame data)
///
/// Return:
/// - void
/// - Error.ZixHttp3_CryptoStream_CryptoBufferExceeded when the end is past 4096
pub fn insert(self: *Self, offset: u64, data: []const u8) Error!void {
    if (offset > self.buf.len or data.len > self.buf.len - offset) {
        return Error.ZixHttp3_CryptoStream_CryptoBufferExceeded;
    }

    const start: usize = @intCast(offset);
    @memcpy(self.buf[start .. start + data.len], data);
    @memset(self.present[start .. start + data.len], true);
}

/// The length of the contiguous prefix from offset 0 (RFC 9001 4). Bytes past a
/// gap wait for the gap.
///
/// Return:
/// - usize (the prefix length)
pub fn readableLen(self: *const Self) usize {
    return std.mem.indexOfScalar(bool, &self.present, false) orelse self.present.len;
}

/// The contiguous handshake bytes TLS may consume.
///
/// Return:
/// - []const u8 (a view into the buffer)
pub fn readable(self: *const Self) []const u8 {
    return self.buf[0..self.readableLen()];
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const TEST_HELLO = [_]u8{ 0x01, 0x00, 0x00, 0x04, 0x01, 0x02, 0x03, 0x04 };

test "zix http3 quic: CryptoStream, in order frames read back whole" {
    var stream: Self = .{};
    try stream.insert(0, TEST_HELLO[0..4]);
    try stream.insert(4, TEST_HELLO[4..8]);

    try std.testing.expectEqualSlices(u8, &TEST_HELLO, stream.readable());
}

test "zix http3 quic: CryptoStream, bytes past a gap wait for it" {
    var stream: Self = .{};
    try stream.insert(4, TEST_HELLO[4..8]);
    try std.testing.expectEqual(@as(usize, 0), stream.readableLen());

    try stream.insert(0, TEST_HELLO[0..4]);
    try std.testing.expectEqualSlices(u8, &TEST_HELLO, stream.readable());
}

test "zix http3 quic: CryptoStream, overlapping frames read back once" {
    var stream: Self = .{};
    try stream.insert(0, TEST_HELLO[0..6]);
    try stream.insert(2, TEST_HELLO[2..8]);

    try std.testing.expectEqualSlices(u8, &TEST_HELLO, stream.readable());
}

test "zix http3 quic: CryptoStream, a frame up to the buffer end fits" {
    var stream: Self = .{};
    const tail: [8]u8 = @splat(0xaa);
    try stream.insert(4096 - 8, &tail);

    try std.testing.expectEqual(@as(usize, 0), stream.readableLen());
}

test "zix http3 quic: CryptoStream, a frame past the buffer is CryptoBufferExceeded" {
    var stream: Self = .{};
    const tail: [8]u8 = @splat(0xaa);

    try std.testing.expectError(
        Error.ZixHttp3_CryptoStream_CryptoBufferExceeded,
        stream.insert(4096 - 7, &tail),
    );
    try std.testing.expectEqual(@as(usize, 0), stream.readableLen());
}

test "zix http3 quic: CryptoStream, a huge offset is CryptoBufferExceeded" {
    var stream: Self = .{};

    try std.testing.expectError(
        Error.ZixHttp3_CryptoStream_CryptoBufferExceeded,
        stream.insert((1 << 62) - 1, TEST_HELLO[0..1]),
    );
}

test "zix http3 quic: CryptoStream, a full buffer reads back 4096 bytes" {
    var stream: Self = .{};
    const whole: [4096]u8 = @splat(0x5a);
    try stream.insert(0, &whole);

    try std.testing.expectEqual(@as(usize, 4096), stream.readableLen());
}

