//! ZIX Webrtc sctp packet Writer
//!
//! ### file: src/zix/udp/webrtc/sctp/packet/Writer.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Builds a packet into a caller buffer.
//!
//! ### note:
//!
//! - The checksum is written by `finish`, so nothing may be edited after it.
//! - The buffer is the path MTU budget. `remaining` says how much room is left, which is what a
//!   sender bundling DATA chunks needs to know.
//!
//! Usage:
//! ```zig
//! var buf: [1200]u8 = undefined;
//! var writer = try packet.Writer.init(&buf, 5000, 5000, peer_tag);
//! try writer.addChunk(.COOKIE_ACK, 0, &.{});
//!
//! const bytes = writer.finish();
//! ```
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
const checksum = @import("../checksum.zig");
const chunk = @import("../chunk.zig");
const packet = @import("../packet.zig");

// --------------------------------------------------------- //
// Fields:

buf: []u8,
len: usize,

const Self = @This();

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// A chunk claims a length below the chunk header size.
    ZixWebrtc_SctpPacketWriter_BadLength,
    /// A common header with no chunks after it, which RFC 9260 3 does not allow.
    ZixWebrtc_SctpPacketWriter_Empty,
    /// The output buffer cannot hold what was asked for.
    ZixWebrtc_SctpPacketWriter_NoSpace,
};

/// Stamp the common header and start an empty packet.
///
/// Param:
/// buf - []u8 (output buffer, sized to the path MTU)
/// source_port - u16
/// destination_port - u16
/// verification_tag - u32 (the peer's initiate tag, or 0 in a packet carrying an INIT)
///
/// Return:
/// - Writer
/// - Error.ZixWebrtc_SctpPacketWriter_NoSpace if the buffer cannot hold a common header
pub fn init(
    buf: []u8,
    source_port: u16,
    destination_port: u16,
    verification_tag: u32,
) Error!Self {
    if (buf.len < packet.COMMON_HEADER_LEN) return Error.ZixWebrtc_SctpPacketWriter_NoSpace;

    std.mem.writeInt(u16, buf[0..2], source_port, .big);
    std.mem.writeInt(u16, buf[2..4], destination_port, .big);
    std.mem.writeInt(u32, buf[4..8], verification_tag, .big);
    @memset(buf[8..packet.COMMON_HEADER_LEN], 0);

    return .{
        .buf = buf,
        .len = packet.COMMON_HEADER_LEN,
    };
}

/// Bytes still available for another chunk, padding included.
///
/// Return:
/// - usize
pub fn remaining(self: Self) usize {
    return self.buf.len - self.len;
}

/// Whether the packet has no chunks yet.
///
/// Return:
/// - bool
pub fn isEmpty(self: Self) bool {
    return self.len == packet.COMMON_HEADER_LEN;
}

/// Append a chunk header and leave its value to the caller.
///
/// Note:
/// - The returned slice is exactly `value_len` bytes and is not zeroed. The padding after it
///   is, so the caller only has to fill what it asked for.
///
/// Param:
/// kind - chunk.Type
/// flags - u8
/// value_len - usize (body size, padding excluded)
///
/// Return:
/// - []u8 to write the body into
/// - Error.ZixWebrtc_SctpPacketWriter_NoSpace if the padded chunk does not fit
/// - Error.ZixWebrtc_SctpPacketWriter_BadLength if the body is too long for the 16-bit length
///   field
pub fn reserveChunk(
    self: *Self,
    kind: chunk.Type,
    flags: u8,
    value_len: usize,
) Error![]u8 {
    const len = chunk.HEADER_LEN + value_len;

    if (len > chunk.MAX_CHUNK_LEN) return Error.ZixWebrtc_SctpPacketWriter_BadLength;

    const total = chunk.paddedLen(len);

    if (self.remaining() < total) return Error.ZixWebrtc_SctpPacketWriter_NoSpace;

    const start = self.len;
    self.buf[start] = @backingInt(kind);
    self.buf[start + 1] = flags;
    std.mem.writeInt(u16, self.buf[start + 2 ..][0..2], @intCast(len), .big);
    @memset(self.buf[start + len ..][0 .. total - len], 0);

    self.len += total;

    return self.buf[start + chunk.HEADER_LEN ..][0..value_len];
}

/// Append a whole chunk.
///
/// Param:
/// kind - chunk.Type
/// flags - u8
/// value - []const u8 (body, padding excluded)
///
/// Return:
/// - void
/// - Error.ZixWebrtc_SctpPacketWriter_NoSpace, Error.ZixWebrtc_SctpPacketWriter_BadLength
pub fn addChunk(self: *Self, kind: chunk.Type, flags: u8, value: []const u8) Error!void {
    const body = try self.reserveChunk(kind, flags, value.len);

    @memcpy(body, value);
}

/// Stamp the checksum and hand back the finished packet.
///
/// Note:
/// - Do not write to the buffer after this. Any change invalidates the checksum.
///
/// Return:
/// - []const u8, the whole packet
/// - Error.ZixWebrtc_SctpPacketWriter_Empty if no chunk was ever added
pub fn finish(self: *Self) Error![]const u8 {
    if (self.isEmpty()) return Error.ZixWebrtc_SctpPacketWriter_Empty;

    checksum.insert(self.buf[0..self.len]) catch |err| switch (err) {
        else => return Error.ZixWebrtc_SctpPacketWriter_NoSpace,
    };

    return self.buf[0..self.len];
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: packet writer, a header and one chunk round trip through parse" {
    var buf: [64]u8 = undefined;
    var writer = try Self.init(&buf, 5000, 5001, 0xDEADBEEF);
    try writer.addChunk(.COOKIE_ACK, 0, &.{});

    const bytes = try writer.finish();
    const parsed = try packet.parse(bytes);

    try std.testing.expectEqual(@as(u16, 5000), parsed.source_port);
    try std.testing.expectEqual(@as(u16, 5001), parsed.destination_port);
    try std.testing.expectEqual(@as(u32, 0xDEADBEEF), parsed.verification_tag);
    try std.testing.expectEqual(chunk.Type.COOKIE_ACK, parsed.firstChunkType());
}

test "zix webrtc sctp: packet writer, bundled chunks come back in the order they went in" {
    var buf: [64]u8 = undefined;
    var writer = try Self.init(&buf, 5000, 5000, 1);
    try writer.addChunk(.SACK, 0, &.{ 0, 0, 0, 7 });
    try writer.addChunk(.HEARTBEAT_ACK, 0, "hb");

    const parsed = try packet.parse(try writer.finish());

    var iterator = parsed.chunks();
    try std.testing.expectEqual(chunk.Type.SACK, iterator.next().?.kind);
    try std.testing.expectEqualStrings("hb", iterator.next().?.value);
    try std.testing.expect(iterator.next() == null);
}

test "zix webrtc sctp: packet writer, reserveChunk hands back a writable body" {
    var buf: [64]u8 = undefined;
    var writer = try Self.init(&buf, 5000, 5000, 1);

    const body = try writer.reserveChunk(.HEARTBEAT, 0, 5);
    @memcpy(body, "hello");

    const parsed = try packet.parse(try writer.finish());

    try std.testing.expectEqualStrings("hello", parsed.find(.HEARTBEAT).?.value);
}

test "zix webrtc sctp: packet writer, the padding after a reserved body is zeroed" {
    var buf: [64]u8 = undefined;
    @memset(&buf, 0xFF);

    var writer = try Self.init(&buf, 5000, 5000, 1);
    const body = try writer.reserveChunk(.HEARTBEAT, 0, 5);
    @memcpy(body, "hello");

    const bytes = try writer.finish();

    // 12 header, 4 chunk header, 5 body, then 3 bytes the caller never touched.
    try std.testing.expectEqual(@as(usize, 24), bytes.len);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0 }, bytes[21..24]);
}

test "zix webrtc sctp: packet writer, remaining tracks the padded cost of each chunk" {
    var buf: [64]u8 = undefined;
    var writer = try Self.init(&buf, 5000, 5000, 1);

    try std.testing.expectEqual(@as(usize, 52), writer.remaining());
    try std.testing.expect(writer.isEmpty());

    try writer.addChunk(.HEARTBEAT, 0, "x");

    // 4 header plus 1 byte padded to 8, not 5.
    try std.testing.expectEqual(@as(usize, 44), writer.remaining());
    try std.testing.expect(!writer.isEmpty());
}

test "zix webrtc sctp: packet writer, a chunk that does not fit errors" {
    var buf: [24]u8 = undefined;
    var writer = try Self.init(&buf, 5000, 5000, 1);
    try writer.addChunk(.COOKIE_ACK, 0, &.{});

    try std.testing.expectError(
        error.ZixWebrtc_SctpPacketWriter_NoSpace,
        writer.addChunk(.HEARTBEAT, 0, "0123456789"),
    );

    // The failed append wrote nothing, so what was already there still ships.
    const parsed = try packet.parse(try writer.finish());
    try std.testing.expectEqual(chunk.Type.COOKIE_ACK, parsed.firstChunkType());
}

test "zix webrtc sctp: packet writer, a buffer smaller than the common header errors" {
    var buf: [8]u8 = undefined;

    try std.testing.expectError(
        error.ZixWebrtc_SctpPacketWriter_NoSpace,
        Self.init(&buf, 5000, 5000, 1),
    );
}

test "zix webrtc sctp: packet writer, finishing with no chunks errors" {
    var buf: [64]u8 = undefined;
    var writer = try Self.init(&buf, 5000, 5000, 1);

    try std.testing.expectError(error.ZixWebrtc_SctpPacketWriter_Empty, writer.finish());
}

test "zix webrtc sctp: packet parse, a flipped byte fails the checksum" {
    var buf: [64]u8 = undefined;
    var writer = try Self.init(&buf, 5000, 5000, 1);
    try writer.addChunk(.HEARTBEAT, 0, "abcd");

    const bytes = try writer.finish();

    // 12 common header, 4 chunk header, 4 body, so the last payload byte is index 19.
    buf[19] ^= 0x01;

    try std.testing.expectError(error.ZixWebrtc_SctpPacket_BadChecksum, packet.parse(bytes));
}

test "zix webrtc sctp: packet parse, a common header with no chunks errors" {
    var buf: [packet.COMMON_HEADER_LEN]u8 = undefined;
    var writer = try Self.init(&buf, 5000, 5000, 1);
    _ = &writer;

    try checksum.insert(&buf);

    try std.testing.expectError(error.ZixWebrtc_SctpPacket_Empty, packet.parse(&buf));
}

test "zix webrtc sctp: packet parse, a broken chunk length errors after the checksum passes" {
    var buf: [64]u8 = undefined;
    var writer = try Self.init(&buf, 5000, 5000, 1);
    try writer.addChunk(.HEARTBEAT, 0, "abcd");

    // Claim a longer chunk than the packet holds, then restamp so the CRC still matches.
    std.mem.writeInt(u16, buf[14..16], 40, .big);
    const bytes = buf[0..writer.len];
    try checksum.insert(bytes);

    try std.testing.expectError(error.ZixWebrtc_SctpPacket_Truncated, packet.parse(bytes));
}

test "zix webrtc sctp: packet parse, an INIT packet carries a zero verification tag" {
    var buf: [64]u8 = undefined;
    var writer = try Self.init(&buf, 5000, 5000, 0);
    try writer.addChunk(.INIT, 0, &.{ 0x12, 0x34, 0x56, 0x78 });

    const parsed = try packet.parse(try writer.finish());

    try std.testing.expectEqual(@as(u32, 0), parsed.verification_tag);
    try std.testing.expect(packet.mustTravelAlone(parsed.firstChunkType()));
}

