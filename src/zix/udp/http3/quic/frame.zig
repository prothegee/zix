//! ZIX Http3 quic frame
//!
//! ### file: src/zix/udp/http3/quic/frame.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! QUIC frame parsing (RFC 9000 12.4, 12.5, 19): reads one frame off a packet
//! payload and checks where a frame type may appear.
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
const varint = @import("varint.zig");

// --------------------------------------------------------- //
// Private:

/// Read one variable-length field and advance the cursor.
fn readField(data: []const u8, pos: *usize) Error!u64 {
    const field = varint.read(data[pos.*..]) catch |err| switch (err) {
        error.ZixHttp3_Varint_Truncated => return Error.ZixHttp3_Frame_Truncated,
    };
    pos.* += field.len;

    return field.value;
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The payload ends inside a frame
    ZixHttp3_Frame_Truncated,
    /// An unknown frame type, or a malformed known frame: FRAME_ENCODING_ERROR
    ZixHttp3_Frame_FrameEncodingError,
    /// A frame type on more bytes than needed: PROTOCOL_VIOLATION (12.4)
    ZixHttp3_Frame_ProtocolViolation,
};

/// The packet number spaces.
pub const Space = @import("space.zig").Space;

/// One parsed frame by value.
pub const Frame = @import("frame_kind.zig").Frame;

/// One parsed frame plus its length.
pub const ParsedFrame = @import("ParsedFrame.zig");

/// Parse one frame from the front of a payload (RFC 9000 19).
///
/// Note:
/// - The frame type must use its shortest encoding (12.4).
/// - A NEW_TOKEN frame is skipped and reported as PING.
///
/// Param:
/// data - []const u8 (the decrypted payload, from the frame type)
///
/// Return:
/// - ParsedFrame (views into `data`)
/// - Error.ZixHttp3_Frame_Truncated when the payload ends inside the frame
/// - Error.ZixHttp3_Frame_FrameEncodingError on an unknown type or an empty NEW_TOKEN
/// - Error.ZixHttp3_Frame_ProtocolViolation on a non-minimal frame type
pub fn parseFrame(data: []const u8) Error!ParsedFrame {
    const type_field = varint.read(data) catch |err| switch (err) {
        error.ZixHttp3_Varint_Truncated => return Error.ZixHttp3_Frame_Truncated,
    };
    if (type_field.len != varint.encodedLen(type_field.value)) {
        return Error.ZixHttp3_Frame_ProtocolViolation;
    }

    const frame_type = type_field.value;
    var pos = type_field.len;

    switch (frame_type) {
        0x00 => {
            var run: usize = 0;
            while (pos + run < data.len and data[pos + run] == 0x00) run += 1;

            return .{
                .frame = .{
                    .padding = run + 1,
                },
                .len = pos + run,
            };
        },
        0x01 => return .{
            .frame = .ping,
            .len = pos,
        },
        0x06 => {
            const offset = try readField(data, &pos);
            const length = try readField(data, &pos);
            if (data.len - pos < length) return Error.ZixHttp3_Frame_Truncated;

            const end = pos + @as(usize, @intCast(length));

            return .{
                .frame = .{
                    .crypto = .{
                        .offset = offset,
                        .data = data[pos..end],
                    },
                },
                .len = end,
            };
        },
        0x07 => {
            const length = try readField(data, &pos);
            if (length == 0) return Error.ZixHttp3_Frame_FrameEncodingError;
            if (data.len - pos < length) return Error.ZixHttp3_Frame_Truncated;

            return .{
                .frame = .ping,
                .len = pos + @as(usize, @intCast(length)),
            };
        },
        0x08...0x0f => {
            const has_offset = frame_type & 0x04 != 0;
            const has_length = frame_type & 0x02 != 0;
            const fin = frame_type & 0x01 != 0;

            const id = try readField(data, &pos);
            const offset = if (has_offset) try readField(data, &pos) else 0;
            const length = if (has_length) try readField(data, &pos) else data.len - pos;
            if (data.len - pos < length) return Error.ZixHttp3_Frame_Truncated;

            const end = pos + @as(usize, @intCast(length));

            return .{
                .frame = .{
                    .stream = .{
                        .id = id,
                        .offset = offset,
                        .fin = fin,
                        .data = data[pos..end],
                    },
                },
                .len = end,
            };
        },
        else => return Error.ZixHttp3_Frame_FrameEncodingError,
    }
}

/// Whether a known frame type may appear in a packet number space (RFC 9000
/// Table 3, the Pkts column).
///
/// Param:
/// frame_type - u64 (the frame type value)
/// space - Space (the packet number space it arrived in)
///
/// Return:
/// - bool (false for an unknown type)
pub fn framePermittedIn(frame_type: u64, space: Space) bool {
    return switch (frame_type) {
        0x00, 0x01 => true,
        0x02, 0x03 => space != .zero_rtt,
        0x06 => space != .zero_rtt,
        0x07 => space == .one_rtt,
        0x1b => space == .one_rtt,
        0x1c => true,
        0x1d => space == .zero_rtt or space == .one_rtt,
        0x1e => space == .one_rtt,
        0x04...0x05, 0x08...0x1a => space == .zero_rtt or space == .one_rtt,
        else => false,
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testHex(comptime text: []const u8) [text.len / 2]u8 {
    const bytes = comptime blk: {
        var buf: [text.len / 2]u8 = undefined;
        _ = std.fmt.hexToBytes(&buf, text) catch |err| switch (err) {
            error.InvalidCharacter,
            error.InvalidLength,
            error.NoSpaceLeft,
            => @compileError("malformed test hex"),
        };

        break :blk buf;
    };

    return bytes;
}

test "zix http3 quic: frame, coalesces a PADDING run" {
    const padding = try parseFrame(&testHex("000000"));

    try std.testing.expectEqual(@as(usize, 3), padding.frame.padding);
    try std.testing.expectEqual(@as(usize, 3), padding.len);
}

test "zix http3 quic: frame, parses PING" {
    const ping = try parseFrame(&testHex("01"));

    try std.testing.expect(ping.frame == .ping);
    try std.testing.expectEqual(@as(usize, 1), ping.len);
}

test "zix http3 quic: frame, parses CRYPTO" {
    const crypto = try parseFrame(&testHex("0600040a0b0c0d"));

    try std.testing.expectEqual(@as(u64, 0), crypto.frame.crypto.offset);
    try std.testing.expectEqualSlices(u8, &testHex("0a0b0c0d"), crypto.frame.crypto.data);
}

test "zix http3 quic: frame, a bare STREAM frame runs to the payload end" {
    const stream = try parseFrame(&testHex("0804deadbeef"));

    try std.testing.expectEqual(@as(u64, 4), stream.frame.stream.id);
    try std.testing.expectEqual(@as(u64, 0), stream.frame.stream.offset);
    try std.testing.expect(!stream.frame.stream.fin);
    try std.testing.expectEqualSlices(u8, &testHex("deadbeef"), stream.frame.stream.data);
}

test "zix http3 quic: frame, a full STREAM frame keeps offset, length, and FIN" {
    const stream = try parseFrame(&testHex("0f04080241420000"));

    try std.testing.expectEqual(@as(u64, 8), stream.frame.stream.offset);
    try std.testing.expect(stream.frame.stream.fin);
    try std.testing.expectEqualSlices(u8, &testHex("4142"), stream.frame.stream.data);
    try std.testing.expectEqual(@as(usize, 6), stream.len);
}

test "zix http3 quic: frame, an unknown type is FrameEncodingError" {
    try std.testing.expectError(
        Error.ZixHttp3_Frame_FrameEncodingError,
        parseFrame(&testHex("20")),
    );
}

test "zix http3 quic: frame, a non-minimal type is ProtocolViolation" {
    try std.testing.expectError(
        Error.ZixHttp3_Frame_ProtocolViolation,
        parseFrame(&testHex("4001")),
    );
}

test "zix http3 quic: frame, an empty NEW_TOKEN is FrameEncodingError" {
    try std.testing.expectError(
        Error.ZixHttp3_Frame_FrameEncodingError,
        parseFrame(&testHex("0700")),
    );
}

test "zix http3 quic: frame, a CRYPTO length past the payload is Truncated" {
    try std.testing.expectError(
        Error.ZixHttp3_Frame_Truncated,
        parseFrame(&testHex("0600050a")),
    );
}

test "zix http3 quic: frame, an empty payload is Truncated" {
    try std.testing.expectError(Error.ZixHttp3_Frame_Truncated, parseFrame(&[_]u8{}));
}

test "zix http3 quic: frame, a huge CRYPTO length is Truncated" {
    try std.testing.expectError(
        Error.ZixHttp3_Frame_Truncated,
        parseFrame(&testHex("0600ffffffffffffffff")),
    );
}

test "zix http3 quic: frame, framePermittedIn follows RFC 9000 Table 3" {
    try std.testing.expect(framePermittedIn(0x00, .initial));
    try std.testing.expect(framePermittedIn(0x01, .initial));
    try std.testing.expect(framePermittedIn(0x02, .initial));
    try std.testing.expect(!framePermittedIn(0x02, .zero_rtt));
    try std.testing.expect(framePermittedIn(0x06, .handshake));
    try std.testing.expect(!framePermittedIn(0x06, .zero_rtt));
    try std.testing.expect(!framePermittedIn(0x08, .initial));
    try std.testing.expect(framePermittedIn(0x08, .one_rtt));
    try std.testing.expect(framePermittedIn(0x07, .one_rtt));
    try std.testing.expect(!framePermittedIn(0x07, .initial));
    try std.testing.expect(!framePermittedIn(0x1e, .handshake));
    try std.testing.expect(framePermittedIn(0x1b, .one_rtt));
    try std.testing.expect(!framePermittedIn(0x1b, .zero_rtt));
    try std.testing.expect(framePermittedIn(0x1a, .zero_rtt));
    try std.testing.expect(framePermittedIn(0x1c, .initial));
    try std.testing.expect(!framePermittedIn(0x1d, .initial));
    try std.testing.expect(!framePermittedIn(0x10, .initial));
    try std.testing.expect(framePermittedIn(0x10, .one_rtt));
}

test "zix http3 quic: frame, framePermittedIn rejects an unknown type" {
    try std.testing.expect(!framePermittedIn(0x40, .one_rtt));
}

