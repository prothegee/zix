//! ZIX Http3 quic stream
//!
//! ### file: src/zix/udp/http3/quic/stream.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! QUIC streams and connection IDs (RFC 9000 2.1, 3, 5.1.1, 19.15): the stream ID
//! namespace, the send and receive state machines, and the NEW_CONNECTION_ID parse.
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
fn readField(body: []const u8, pos: *usize) Error!u64 {
    const value = varint.read(body[pos.*..]) catch |err| switch (err) {
        error.ZixHttp3_Varint_Truncated => return Error.ZixHttp3_Stream_Truncated,
    };
    pos.* += value.len;

    return value.value;
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The frame body ends inside a field
    ZixHttp3_Stream_Truncated,
    /// CID length out of 1 to 20, or Retire Prior To past the Sequence Number:
    /// FRAME_ENCODING_ERROR
    ZixHttp3_Stream_FrameEncodingError,
};

/// The four stream types.
pub const StreamType = @import("stream_type.zig").StreamType;

/// The sending part states.
pub const SendState = @import("send_state.zig").SendState;

/// The sending part events.
pub const SendEvent = @import("send_event.zig").SendEvent;

/// The receiving part states.
pub const RecvState = @import("recv_state.zig").RecvState;

/// The receiving part events.
pub const RecvEvent = @import("recv_event.zig").RecvEvent;

/// The validated NEW_CONNECTION_ID fields.
pub const NewConnId = @import("NewConnId.zig");

/// The pool of connection IDs a peer issued.
pub const ConnIdPool = @import("ConnIdPool.zig");

/// Classify a stream ID (RFC 9000 2.1): bit 0x01 is the initiator, bit 0x02 the
/// direction.
///
/// Param:
/// id - u64 (the stream ID)
///
/// Return:
/// - StreamType (the type)
pub fn streamType(id: u64) StreamType {
    const low: u2 = @truncate(id);

    return @fromBackingInt(low);
}

/// Whether the client opened the stream (RFC 9000 2.1): the low bit is 0.
///
/// Param:
/// id - u64 (the stream ID)
///
/// Return:
/// - bool (true for a client stream)
pub fn clientInitiated(id: u64) bool {
    return id & 0x01 == 0;
}

/// Whether the stream is unidirectional (RFC 9000 2.1): the second bit is 1.
///
/// Param:
/// id - u64 (the stream ID)
///
/// Return:
/// - bool (true for a unidirectional stream)
pub fn unidirectional(id: u64) bool {
    return id & 0x02 != 0;
}

/// Apply a sending part event (RFC 9000 3.1, Figure 2).
///
/// Param:
/// state - SendState (the current state)
/// event - SendEvent (the event)
///
/// Return:
/// - ?SendState (the next state, null when not legal, also in the terminal states)
pub fn sendTransition(state: SendState, event: SendEvent) ?SendState {
    return switch (state) {
        .ready => switch (event) {
            .send_stream => .send,
            .send_reset => .reset_sent,
            .send_fin, .recv_all_acks, .recv_reset_ack => null,
        },
        .send => switch (event) {
            .send_fin => .data_sent,
            .send_reset => .reset_sent,
            .send_stream, .recv_all_acks, .recv_reset_ack => null,
        },
        .data_sent => switch (event) {
            .recv_all_acks => .data_recvd,
            .send_reset => .reset_sent,
            .send_stream, .send_fin, .recv_reset_ack => null,
        },
        .reset_sent => switch (event) {
            .recv_reset_ack => .reset_recvd,
            .send_stream, .send_fin, .recv_all_acks, .send_reset => null,
        },
        .data_recvd, .reset_recvd => null,
    };
}

/// Apply a receiving part event (RFC 9000 3.2, Figure 3).
///
/// Param:
/// state - RecvState (the current state)
/// event - RecvEvent (the event)
///
/// Return:
/// - ?RecvState (the next state, null when not legal, also in the terminal states)
pub fn recvTransition(state: RecvState, event: RecvEvent) ?RecvState {
    return switch (state) {
        .recv => switch (event) {
            .recv_stream => .recv,
            .recv_fin => .size_known,
            .recv_reset => .reset_recvd,
            .recv_all_data, .app_read_all, .app_read_reset => null,
        },
        .size_known => switch (event) {
            .recv_all_data => .data_recvd,
            .recv_reset => .reset_recvd,
            .recv_stream, .recv_fin, .app_read_all, .app_read_reset => null,
        },
        .data_recvd => switch (event) {
            .app_read_all => .data_read,
            .recv_reset => .reset_recvd,
            .recv_stream, .recv_fin, .recv_all_data, .app_read_reset => null,
        },
        .reset_recvd => switch (event) {
            .app_read_reset => .reset_read,
            .recv_stream, .recv_fin, .recv_all_data, .app_read_all, .recv_reset => null,
        },
        .data_read, .reset_read => null,
    };
}

/// Parse and validate a NEW_CONNECTION_ID frame body, the bytes after the 0x18
/// type (RFC 9000 19.15).
///
/// Param:
/// body - []const u8 (the frame body)
///
/// Return:
/// - NewConnId (the validated fields)
/// - Error.ZixHttp3_Stream_Truncated when the body ends before the reset token
/// - Error.ZixHttp3_Stream_FrameEncodingError on a bad length or Retire Prior To
pub fn parseNewConnectionId(body: []const u8) Error!NewConnId {
    var pos: usize = 0;

    const seq = try readField(body, &pos);
    const retire_prior_to = try readField(body, &pos);
    if (retire_prior_to > seq) return Error.ZixHttp3_Stream_FrameEncodingError;
    if (pos >= body.len) return Error.ZixHttp3_Stream_Truncated;

    const length = body[pos];
    if (length < 1 or length > 20) return Error.ZixHttp3_Stream_FrameEncodingError;
    if (body.len - pos - 1 < @as(usize, length) + 16) return Error.ZixHttp3_Stream_Truncated;

    return .{
        .seq = seq,
        .retire_prior_to = retire_prior_to,
        .length = length,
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

test "zix http3 quic: stream, streamType follows RFC 9000 Table 1" {
    try std.testing.expectEqual(StreamType.client_bidi, streamType(0));
    try std.testing.expectEqual(StreamType.server_bidi, streamType(1));
    try std.testing.expectEqual(StreamType.client_uni, streamType(2));
    try std.testing.expectEqual(StreamType.server_uni, streamType(3));
}

test "zix http3 quic: stream, streamType of the largest ID is server_uni" {
    try std.testing.expectEqual(StreamType.server_uni, streamType((1 << 62) - 1));
}

test "zix http3 quic: stream, clientInitiated reads the low bit" {
    try std.testing.expect(clientInitiated(4));
    try std.testing.expect(!clientInitiated(5));
}

test "zix http3 quic: stream, unidirectional reads the second bit" {
    try std.testing.expect(unidirectional(2));
    try std.testing.expect(!unidirectional(0));
}

test "zix http3 quic: stream, sendTransition follows RFC 9000 Figure 2" {
    try std.testing.expectEqual(SendState.send, sendTransition(.ready, .send_stream).?);
    try std.testing.expectEqual(SendState.data_sent, sendTransition(.send, .send_fin).?);
    try std.testing.expectEqual(
        SendState.data_recvd,
        sendTransition(.data_sent, .recv_all_acks).?,
    );
    try std.testing.expectEqual(SendState.reset_sent, sendTransition(.ready, .send_reset).?);
    try std.testing.expectEqual(
        SendState.reset_recvd,
        sendTransition(.reset_sent, .recv_reset_ack).?,
    );
}

test "zix http3 quic: stream, sendTransition rejects an illegal event" {
    try std.testing.expect(sendTransition(.data_recvd, .send_reset) == null);
    try std.testing.expect(sendTransition(.ready, .recv_all_acks) == null);
}

test "zix http3 quic: stream, recvTransition follows RFC 9000 Figure 3" {
    try std.testing.expectEqual(RecvState.size_known, recvTransition(.recv, .recv_fin).?);
    try std.testing.expectEqual(
        RecvState.data_recvd,
        recvTransition(.size_known, .recv_all_data).?,
    );
    try std.testing.expectEqual(
        RecvState.data_read,
        recvTransition(.data_recvd, .app_read_all).?,
    );
    try std.testing.expectEqual(RecvState.reset_recvd, recvTransition(.recv, .recv_reset).?);
    try std.testing.expectEqual(
        RecvState.reset_read,
        recvTransition(.reset_recvd, .app_read_reset).?,
    );
}

test "zix http3 quic: stream, recvTransition rejects an illegal event" {
    try std.testing.expect(recvTransition(.data_read, .recv_stream) == null);
    try std.testing.expect(recvTransition(.size_known, .app_read_all) == null);
}

test "zix http3 quic: stream, parseNewConnectionId reads a whole frame" {
    const body = testHex("010008f067a5502a4262b5" ++ "0102030405060708090a0b0c0d0e0f10");
    const frame = try parseNewConnectionId(&body);

    try std.testing.expectEqual(@as(u64, 1), frame.seq);
    try std.testing.expectEqual(@as(u8, 8), frame.length);
}

test "zix http3 quic: stream, a zero CID length is FrameEncodingError" {
    try std.testing.expectError(
        Error.ZixHttp3_Stream_FrameEncodingError,
        parseNewConnectionId(&testHex("010000")),
    );
}

test "zix http3 quic: stream, a 21-byte CID length is FrameEncodingError" {
    try std.testing.expectError(
        Error.ZixHttp3_Stream_FrameEncodingError,
        parseNewConnectionId(&testHex("010015")),
    );
}

test "zix http3 quic: stream, Retire Prior To past the sequence is FrameEncodingError" {
    try std.testing.expectError(
        Error.ZixHttp3_Stream_FrameEncodingError,
        parseNewConnectionId(&testHex("010208")),
    );
}

test "zix http3 quic: stream, a body cut before the reset token is Truncated" {
    try std.testing.expectError(
        Error.ZixHttp3_Stream_Truncated,
        parseNewConnectionId(&testHex("010008f067a5502a4262b501")),
    );
}

test "zix http3 quic: stream, a body cut before the length is Truncated" {
    try std.testing.expectError(
        Error.ZixHttp3_Stream_Truncated,
        parseNewConnectionId(&testHex("0100")),
    );
}

