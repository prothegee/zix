//! ZIX Http3 h3 request
//!
//! ### file: src/zix/udp/http3/h3/request.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Request decode from a decrypted 1-RTT payload: the client request streams, their
//! HEADERS read through the QPACK static table, and the DATA frames after them as
//! the body.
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
const varint = @import("../quic/varint.zig");
const qpack = @import("qpack/qpack.zig");
const FrameWalk = @import("FrameWalk.zig");

// --------------------------------------------------------- //
// Private:

/// Read one varint, null when cut.
fn readVarint(buf: []const u8) ?varint.Varint {
    return varint.read(buf) catch |err| switch (err) {
        error.ZixHttp3_Varint_Truncated => null,
    };
}

/// Skip `n` varints from `start`. Null when one is cut.
fn skipVarints(buf: []const u8, start: usize, n: usize) ?usize {
    var pos = start;
    for (0..n) |_| {
        const value = readVarint(buf[pos..]) orelse return null;
        pos += value.len;
    }

    return pos;
}

/// Skip a varint length and that many bytes (CRYPTO data, token, reason).
fn skipLenBlob(buf: []const u8, start: usize) ?usize {
    const len = readVarint(buf[start..]) orelse return null;
    const after = start + len.len;
    if (len.value > buf.len - after) return null;

    return after + @as(usize, @intCast(len.value));
}

/// Read the request line fields out of a HEADERS field section (RFC 9204 4.5).
///
/// Note:
/// - Static Indexed and Literal with Name Reference lines are read. Any other
///   representation ends the scan, the pseudo fields come first.
fn decodeHeaders(section: []const u8) ?DecodedRequest {
    const ric = qpack.decodePrefixedInt(section, 8) catch |err| switch (err) {
        error.ZixHttp3_Qpack_Truncated,
        error.ZixHttp3_Qpack_IntegerOverflow,
        error.ZixHttp3_Qpack_NotIndexed,
        error.ZixHttp3_Qpack_NotLiteralNameRef,
        => return null,
    };
    var pos = ric.len;
    const base = qpack.decodePrefixedInt(section[pos..], 7) catch |err| switch (err) {
        error.ZixHttp3_Qpack_Truncated,
        error.ZixHttp3_Qpack_IntegerOverflow,
        error.ZixHttp3_Qpack_NotIndexed,
        error.ZixHttp3_Qpack_NotLiteralNameRef,
        => return null,
    };
    pos += base.len;

    var decoded: DecodedRequest = .{
        .method = "",
        .path = "",
    };

    while (pos < section.len) {
        const lead = section[pos];

        if (lead & 0x80 != 0) {
            const line = qpack.decodeIndexedFieldLine(section[pos..]) catch |err| switch (err) {
                error.ZixHttp3_Qpack_Truncated,
                error.ZixHttp3_Qpack_IntegerOverflow,
                error.ZixHttp3_Qpack_NotIndexed,
                error.ZixHttp3_Qpack_NotLiteralNameRef,
                => return null,
            };
            pos += line.len;

            const entry = if (line.static) qpack.staticEntry(line.index) else null;
            if (entry) |field| {
                if (std.mem.eql(u8, field.name, ":method")) decoded.method = field.value;
                if (std.mem.eql(u8, field.name, ":path")) decoded.path = field.value;
                if (std.mem.eql(u8, field.name, "accept-encoding")) {
                    decoded.accept_encoding = field.value;
                }
            }
        } else if (lead & 0xc0 == 0x40) {
            const line = qpack.decodeLiteralNameRef(section[pos..]) catch |err| switch (err) {
                error.ZixHttp3_Qpack_Truncated,
                error.ZixHttp3_Qpack_IntegerOverflow,
                error.ZixHttp3_Qpack_NotIndexed,
                error.ZixHttp3_Qpack_NotLiteralNameRef,
                => return null,
            };
            pos += line.len;

            const entry = if (line.static) qpack.staticEntry(line.name_index) else null;
            if (entry) |field| {
                if (std.mem.eql(u8, field.name, ":method")) decoded.method = line.value;
                if (std.mem.eql(u8, field.name, ":path")) {
                    decoded.path = line.value;
                    decoded.path_huffman = line.huffman;
                }
                if (std.mem.eql(u8, field.name, "accept-encoding")) {
                    decoded.accept_encoding = line.value;
                    decoded.accept_encoding_huffman = line.huffman;
                }
            }
        } else {
            break;
        }

        const have_all =
            decoded.method.len != 0 and
            decoded.path.len != 0 and
            decoded.accept_encoding.len != 0;
        if (have_all) break;
    }

    if (decoded.method.len == 0 or decoded.path.len == 0) return null;

    return decoded;
}

/// Walk the HTTP/3 frames of a request stream read-only: the first HEADERS gives
/// the request line, the DATA frames after it the body (RFC 9114 4.1).
///
/// Note:
/// - Only the first DATA frame is delivered, separate frames are not adjacent.
///   Every frame is counted into `body_received`, so a split body is detectable.
fn decodeRequestStream(stream_data: []const u8) ?DecodedRequest {
    var decoded: DecodedRequest = undefined;
    var have_headers = false;
    var walk: FrameWalk = .{
        .total = stream_data.len,
    };

    while (walk.next(stream_data)) |frame| {
        const frame_data = stream_data[frame.start..][0..frame.len];

        if (frame.cut) {
            if (frame.kind == 0x00 and have_headers) {
                if (decoded.body.len == 0) decoded.body = frame_data;
                decoded.body_received += frame_data.len;
            }

            break;
        }

        switch (frame.kind) {
            0x01 => {
                if (have_headers) break;

                decoded = decodeHeaders(frame_data) orelse return null;
                have_headers = true;
            },
            0x00 => {
                if (!have_headers) return null;

                if (decoded.body.len == 0) decoded.body = frame_data;
                decoded.body_received += frame_data.len;
            },
            else => {},
        }
    }

    if (!have_headers) return null;

    decoded.body_complete = walk.intact and decoded.body.len == decoded.body_received;

    return decoded;
}

// --------------------------------------------------------- //
// Public:

/// A decoded request.
pub const DecodedRequest = @import("DecodedRequest.zig");

/// A request with its stream ID.
pub const StreamRequest = @import("StreamRequest.zig");

/// One request stream frame of a payload.
pub const StreamPiece = @import("StreamPiece.zig");

/// One parsed QUIC STREAM frame.
pub const ParsedStream = @import("ParsedStream.zig");

/// The most request streams decoded from one packet. The packet is acknowledged
/// whole, so a request left out would be dropped but acked and its stream stalls.
pub const MAX_REQUESTS_PER_PACKET = 96;

/// Decode the first request of a 1-RTT payload.
///
/// Param:
/// payload - []const u8 (the decrypted 1-RTT payload)
///
/// Return:
/// - ?DecodedRequest (null when no request HEADERS are present)
pub fn parseRequest(payload: []const u8) ?DecodedRequest {
    var one: [1]StreamRequest = undefined;
    if (parseRequests(payload, &one) == 0) return null;

    return one[0].request;
}

/// Decode every request stream of a 1-RTT payload in arrival order.
///
/// Param:
/// payload - []const u8 (the decrypted 1-RTT payload)
/// out - []StreamRequest (the destination, decoding stops when full)
///
/// Return:
/// - usize (the requests written)
pub fn parseRequests(payload: []const u8, out: []StreamRequest) usize {
    var pieces: [MAX_REQUESTS_PER_PACKET]StreamPiece = undefined;
    const limit = @min(out.len, pieces.len);
    const piece_count = parseStreamPieces(payload, pieces[0..limit]);

    var count: usize = 0;
    for (pieces[0..piece_count]) |piece| {
        const decoded = piece.request orelse continue;
        out[count] = .{
            .stream_id = piece.stream_id,
            .request = decoded,
        };
        count += 1;
    }

    return count;
}

/// Walk every client request stream STREAM frame of a 1-RTT payload in arrival
/// order, decoding the ones that carry a request head.
///
/// Note:
/// - A body often arrives in a later packet than its HEADERS. Handing back heads
///   and continuations lets the caller join them.
///
/// Param:
/// payload - []const u8 (the decrypted 1-RTT payload)
/// out - []StreamPiece (the destination, the walk stops when full)
///
/// Return:
/// - usize (the pieces written)
pub fn parseStreamPieces(payload: []const u8, out: []StreamPiece) usize {
    var count: usize = 0;
    var pos: usize = 0;
    while (pos < payload.len and count < out.len) {
        const kind = readVarint(payload[pos..]) orelse break;

        if (!isStreamFrameType(kind.value)) {
            pos += skipFrame(payload[pos..]) orelse break;

            continue;
        }

        const stream = parseStreamFrame(payload[pos..]) orelse break;
        pos += stream.consumed;
        if (stream.id & 0x03 != 0) continue;

        const at_start = stream.offset == 0;
        out[count] = .{
            .stream_id = stream.id,
            .offset = stream.offset,
            .fin = stream.fin,
            .data = stream.data,
            .request = if (at_start) decodeStreamRequest(stream.data, stream.fin) else null,
        };
        count += 1;
    }

    return count;
}

/// Decode a request out of request stream bytes from offset 0, read-only.
///
/// Param:
/// stream_data - []const u8 (the stream bytes, as HTTP/3 frames)
/// ended - bool (whether the client ended the stream)
///
/// Return:
/// - ?DecodedRequest (null without a HEADERS frame this decode reads)
pub fn decodeStreamRequest(stream_data: []const u8, ended: bool) ?DecodedRequest {
    var decoded = decodeRequestStream(stream_data) orelse return null;
    decoded.body_complete = decoded.body_complete and ended;

    return decoded;
}

/// Decode a request out of a buffer the caller owns, joining its DATA frames into
/// one body in place.
///
/// Note:
/// - Every payload moves back by at least the frame header it leaves (two bytes),
///   so the move never overwrites a byte not yet read.
/// - The caller must own `stream_data`. The reassembly pool does, the decrypted
///   packet does not (the serve path walks it again).
///
/// Param:
/// stream_data - []u8 (the stream bytes from offset 0, owned by the caller)
/// ended - bool (whether the client ended the stream)
///
/// Return:
/// - ?DecodedRequest (`body` slices `stream_data`, null without HEADERS)
pub fn decodeAssembledRequest(stream_data: []u8, ended: bool) ?DecodedRequest {
    var decoded: DecodedRequest = undefined;
    var have_headers = false;
    var walk: FrameWalk = .{
        .total = stream_data.len,
    };
    var body_start: usize = 0;
    var body_end: usize = 0;

    while (walk.next(stream_data)) |frame| {
        const is_data = frame.kind == 0x00;
        if (frame.cut and !(is_data and have_headers)) break;

        switch (frame.kind) {
            0x01 => {
                if (have_headers) break;

                const section = stream_data[frame.start..][0..frame.len];
                decoded = decodeHeaders(section) orelse return null;
                have_headers = true;
            },
            0x00 => {
                if (!have_headers) return null;

                if (decoded.body_received == 0) {
                    body_start = frame.start;
                    body_end = frame.start;
                }

                const source = stream_data[frame.start..][0..frame.len];
                std.mem.copyForwards(u8, stream_data[body_end..][0..frame.len], source);
                body_end += frame.len;
                decoded.body_received += frame.len;
            },
            else => {},
        }

        if (frame.cut) break;
    }

    if (!have_headers) return null;

    decoded.body = stream_data[body_start..body_end];
    decoded.body_complete = walk.intact and ended;

    return decoded;
}

/// Sum the STREAM payload bytes of a 1-RTT payload across every stream, for the
/// connection flow control (RFC 9000 4.1).
///
/// Param:
/// payload - []const u8 (the decrypted 1-RTT payload)
///
/// Return:
/// - u64 (the stream bytes)
pub fn streamBytes(payload: []const u8) u64 {
    var total: u64 = 0;
    var pos: usize = 0;
    while (pos < payload.len) {
        const kind = readVarint(payload[pos..]) orelse break;

        if (!isStreamFrameType(kind.value)) {
            pos += skipFrame(payload[pos..]) orelse break;

            continue;
        }

        const stream = parseStreamFrame(payload[pos..]) orelse break;
        total += stream.data.len;
        pos += stream.consumed;
    }

    return total;
}

/// Whether a frame type is STREAM (RFC 9000 19.8): 0x08 to 0x0f.
///
/// Param:
/// frame_type - u64 (the frame type)
///
/// Return:
/// - bool (true for STREAM)
pub fn isStreamFrameType(frame_type: u64) bool {
    return frame_type >= 0x08 and frame_type <= 0x0f;
}

/// Parse a STREAM frame from its type byte (RFC 9000 19.8).
///
/// Param:
/// buf - []const u8 (the payload, from the frame type)
///
/// Return:
/// - ?ParsedStream (null when cut or not a STREAM frame)
pub fn parseStreamFrame(buf: []const u8) ?ParsedStream {
    const kind = readVarint(buf) orelse return null;
    if (!isStreamFrameType(kind.value)) return null;

    const frame_type = kind.value;
    var pos = kind.len;

    const id = readVarint(buf[pos..]) orelse return null;
    pos += id.len;

    var offset: u64 = 0;
    if (frame_type & 0x04 != 0) {
        const offset_field = readVarint(buf[pos..]) orelse return null;
        pos += offset_field.len;
        offset = offset_field.value;
    }

    var length: usize = buf.len - pos;
    if (frame_type & 0x02 != 0) {
        const len_field = readVarint(buf[pos..]) orelse return null;
        pos += len_field.len;
        if (len_field.value > buf.len - pos) return null;

        length = @intCast(len_field.value);
    }

    return .{
        .id = id.value,
        .data = buf[pos .. pos + length],
        .consumed = pos + length,
        .offset = offset,
        .fin = frame_type & 0x01 != 0,
    };
}

/// Skip one non-STREAM QUIC frame (RFC 9000 19).
///
/// Param:
/// buf - []const u8 (the payload, from the frame type)
///
/// Return:
/// - ?usize (the bytes it took, null when cut, unknown, or STREAM)
pub fn skipFrame(buf: []const u8) ?usize {
    const kind = readVarint(buf) orelse return null;
    const pos = kind.len;

    return switch (kind.value) {
        0x00, 0x01, 0x1e => pos,
        0x02, 0x03 => blk: {
            var at = skipVarints(buf, pos, 2) orelse return null;
            const range_count = readVarint(buf[at..]) orelse return null;
            at = skipVarints(buf, at + range_count.len, 1) orelse return null;

            var index: u64 = 0;
            while (index < range_count.value) : (index += 1) {
                at = skipVarints(buf, at, 2) orelse return null;
            }
            if (kind.value == 0x03) at = skipVarints(buf, at, 3) orelse return null;

            break :blk at;
        },
        0x04 => skipVarints(buf, pos, 3),
        0x05, 0x11, 0x15 => skipVarints(buf, pos, 2),
        0x10, 0x12, 0x13, 0x14, 0x16, 0x17, 0x19 => skipVarints(buf, pos, 1),
        0x06 => skipLenBlob(buf, skipVarints(buf, pos, 1) orelse return null),
        0x07 => skipLenBlob(buf, pos),
        0x18 => blk: {
            const after = skipVarints(buf, pos, 2) orelse return null;
            if (after >= buf.len) return null;

            const end = after + 1 + @as(usize, buf[after]) + 16;
            break :blk if (end <= buf.len) end else null;
        },
        0x1a, 0x1b => if (pos + 8 <= buf.len) pos + 8 else null,
        0x1c, 0x1d => blk: {
            var at = skipVarints(buf, pos, 1) orelse return null;
            if (kind.value == 0x1c) at = skipVarints(buf, at, 1) orelse return null;

            break :blk skipLenBlob(buf, at);
        },
        else => null,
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

/// HEADERS with :method POST (0xd4) and :path /baseline2 as a literal (0x51).
const TEST_POST = "010f" ++ "0000" ++ "d4" ++ "510a" ++ "2f626173656c696e6532";

/// HEADERS with :method GET (0xd1) and :path /baseline2.
const TEST_GET = "010f" ++ "0000" ++ "d1" ++ "510a" ++ "2f626173656c696e6532";

/// A DATA frame carrying "20".
const TEST_DATA_20 = "0002" ++ "3230";

/// An ACK frame, largest 0, to skip.
const TEST_ACK = "0200000000";

test "zix http3 h3: request, streamBytes sums every stream past other frames" {
    const payload = testHex(TEST_ACK ++ "0a0011" ++ TEST_GET ++ "0a0203" ++ "000400");

    try std.testing.expectEqual(@as(u64, 20), streamBytes(&payload));
    try std.testing.expectEqual(@as(u64, 0), streamBytes(&testHex(TEST_ACK)));
}

test "zix http3 h3: request, parseRequest reads method and path past an ACK" {
    const decoded = parseRequest(&testHex(TEST_ACK ++ "0a0011" ++ TEST_GET)).?;

    try std.testing.expectEqualStrings("GET", decoded.method);
    try std.testing.expectEqualStrings("/baseline2", decoded.path);
    try std.testing.expect(!decoded.path_huffman);
    try std.testing.expectEqual(@as(usize, 0), decoded.accept_encoding.len);
}

test "zix http3 h3: request, parseRequest reads accept-encoding from static entry 31" {
    const headers = "0110" ++ "0000" ++ "d1" ++ "510a" ++ "2f626173656c696e6532" ++ "df";
    const decoded = parseRequest(&testHex(TEST_ACK ++ "0a0012" ++ headers)).?;

    try std.testing.expectEqualStrings("gzip, deflate, br", decoded.accept_encoding);
    try std.testing.expect(!decoded.accept_encoding_huffman);
}

test "zix http3 h3: request, parseRequest without a request stream is null" {
    try std.testing.expect(parseRequest(&testHex(TEST_ACK)) == null);
}

test "zix http3 h3: request, parseRequests keeps each stream ID" {
    const payload = testHex(TEST_ACK ++ "0a0011" ++ TEST_GET ++ "0a0411" ++ TEST_GET);
    var reqs: [4]StreamRequest = undefined;

    try std.testing.expectEqual(@as(usize, 2), parseRequests(&payload, &reqs));
    try std.testing.expectEqual(@as(u64, 0), reqs[0].stream_id);
    try std.testing.expectEqual(@as(u64, 4), reqs[1].stream_id);
    try std.testing.expectEqualStrings("/baseline2", reqs[1].request.path);
}

test "zix http3 h3: request, parseStreamFrame reads FIN and the offset" {
    const ended = parseStreamFrame(&testHex("0b0002" ++ "3230")).?;
    const more = parseStreamFrame(&testHex("0e000802" ++ "3232")).?;

    try std.testing.expect(ended.fin);
    try std.testing.expectEqualStrings("20", ended.data);
    try std.testing.expect(!more.fin);
    try std.testing.expectEqual(@as(u64, 8), more.offset);
}

test "zix http3 h3: request, parseStreamFrame with a length past the payload is null" {
    try std.testing.expect(parseStreamFrame(&testHex("0a0010" ++ "3230")) == null);
}

test "zix http3 h3: request, parseStreamFrame on another frame type is null" {
    try std.testing.expect(parseStreamFrame(&testHex("02000000")) == null);
}

test "zix http3 h3: request, a POST body in one frame is whole" {
    const decoded = parseRequest(&testHex(TEST_ACK ++ "0b0015" ++ TEST_POST ++ TEST_DATA_20)).?;

    try std.testing.expectEqualStrings("POST", decoded.method);
    try std.testing.expectEqualStrings("20", decoded.body);
    try std.testing.expectEqual(@as(u64, 2), decoded.body_received);
    try std.testing.expect(decoded.body_complete);
}

test "zix http3 h3: request, a body without FIN is not whole" {
    const decoded = parseRequest(&testHex(TEST_ACK ++ "0a0015" ++ TEST_POST ++ TEST_DATA_20)).?;

    try std.testing.expectEqualStrings("20", decoded.body);
    try std.testing.expect(!decoded.body_complete);
}

test "zix http3 h3: request, a split body delivers the first frame and counts both" {
    const payload = testHex(TEST_ACK ++ "0b0019" ++ TEST_POST ++ TEST_DATA_20 ++ "00023232");
    const decoded = parseRequest(&payload).?;

    try std.testing.expectEqualStrings("20", decoded.body);
    try std.testing.expectEqual(@as(u64, 4), decoded.body_received);
    try std.testing.expect(!decoded.body_complete);
}

test "zix http3 h3: request, a GET without body is whole" {
    const decoded = parseRequest(&testHex(TEST_ACK ++ "0b0011" ++ TEST_GET)).?;

    try std.testing.expectEqual(@as(usize, 0), decoded.body.len);
    try std.testing.expect(decoded.body_complete);
}

test "zix http3 h3: request, a frame past the stream start is a continuation" {
    const payload = testHex("0f000815" ++ TEST_POST ++ TEST_DATA_20);
    var pieces: [2]StreamPiece = undefined;

    try std.testing.expectEqual(@as(usize, 1), parseStreamPieces(&payload, &pieces));
    try std.testing.expectEqual(@as(u64, 8), pieces[0].offset);
    try std.testing.expect(pieces[0].request == null);
    try std.testing.expect(parseRequest(&payload) == null);
}

test "zix http3 h3: request, parseStreamPieces returns the head and the continuation" {
    const head = "0a0011" ++ TEST_POST;
    const payload = testHex(head ++ "0f001104" ++ TEST_DATA_20);
    var pieces: [4]StreamPiece = undefined;

    try std.testing.expectEqual(@as(usize, 2), parseStreamPieces(&payload, &pieces));
    try std.testing.expectEqualStrings("POST", pieces[0].request.?.method);
    try std.testing.expect(!pieces[0].request.?.body_complete);
    try std.testing.expect(pieces[1].request == null);
    try std.testing.expectEqual(@as(u64, 17), pieces[1].offset);
    try std.testing.expectEqualSlices(u8, &testHex(TEST_DATA_20), pieces[1].data);
}

test "zix http3 h3: request, parseStreamPieces skips uni streams" {
    const payload = testHex("0a0203" ++ "000400");
    var pieces: [2]StreamPiece = undefined;

    try std.testing.expectEqual(@as(usize, 0), parseStreamPieces(&payload, &pieces));
}

test "zix http3 h3: request, decodeStreamRequest reads reassembled bytes" {
    const assembled = testHex(TEST_POST ++ TEST_DATA_20);
    const ended = decodeStreamRequest(&assembled, true).?;
    const open = decodeStreamRequest(&assembled, false).?;

    try std.testing.expectEqualStrings("20", ended.body);
    try std.testing.expect(ended.body_complete);
    try std.testing.expect(!open.body_complete);
}

test "zix http3 h3: request, decodeAssembledRequest joins several DATA frames" {
    var assembled = testHex(TEST_POST ++ TEST_DATA_20 ++ "00023232" ++ "0003343536");
    const decoded = decodeAssembledRequest(&assembled, true).?;

    try std.testing.expectEqualStrings("POST", decoded.method);
    try std.testing.expectEqualStrings("/baseline2", decoded.path);
    try std.testing.expectEqualStrings("2022456", decoded.body);
    try std.testing.expectEqual(@as(u64, 7), decoded.body_received);
    try std.testing.expect(decoded.body_complete);
}

test "zix http3 h3: request, decodeAssembledRequest keeps the body inside the buffer" {
    var assembled = testHex(TEST_POST ++ TEST_DATA_20 ++ "00023232");
    const decoded = decodeAssembledRequest(&assembled, true).?;
    const start = @intFromPtr(&assembled);

    try std.testing.expect(@intFromPtr(decoded.body.ptr) >= start);
    try std.testing.expect(
        @intFromPtr(decoded.body.ptr) + decoded.body.len <= start + assembled.len,
    );
}

test "zix http3 h3: request, decodeAssembledRequest reports a cut DATA frame short" {
    var assembled = testHex(TEST_POST ++ TEST_DATA_20 ++ "00103232");
    const decoded = decodeAssembledRequest(&assembled, true).?;

    try std.testing.expectEqualStrings("2022", decoded.body);
    try std.testing.expect(!decoded.body_complete);
}

test "zix http3 h3: request, trailers close a joined body as whole" {
    var assembled = testHex(TEST_POST ++ TEST_DATA_20 ++ "00023232" ++ "01020000");
    const decoded = decodeAssembledRequest(&assembled, true).?;

    try std.testing.expectEqualStrings("2022", decoded.body);
    try std.testing.expect(decoded.body_complete);
}

test "zix http3 h3: request, both decodes agree on a single frame body" {
    var assembled = testHex(TEST_POST ++ TEST_DATA_20);
    const read_only = decodeStreamRequest(&assembled, true).?;
    const joined = decodeAssembledRequest(&assembled, true).?;

    try std.testing.expectEqualSlices(u8, read_only.body, joined.body);
    try std.testing.expectEqual(read_only.body_complete, joined.body_complete);
}

test "zix http3 h3: request, DATA before HEADERS is null" {
    var assembled = testHex(TEST_DATA_20 ++ TEST_POST);

    try std.testing.expect(decodeAssembledRequest(&assembled, true) == null);
    try std.testing.expect(
        parseRequest(&testHex("0b0015" ++ TEST_DATA_20 ++ TEST_POST)) == null,
    );
}

test "zix http3 h3: request, a cut DATA frame is delivered short" {
    const decoded = parseRequest(&testHex("0900" ++ TEST_POST ++ "00103230")).?;

    try std.testing.expectEqualStrings("20", decoded.body);
    try std.testing.expect(!decoded.body_complete);
}

test "zix http3 h3: request, coalesced requests keep their own body" {
    const payload = testHex("0b0015" ++ TEST_POST ++ TEST_DATA_20 ++ "0b0411" ++ TEST_GET);
    var reqs: [4]StreamRequest = undefined;

    try std.testing.expectEqual(@as(usize, 2), parseRequests(&payload, &reqs));
    try std.testing.expectEqualStrings("20", reqs[0].request.body);
    try std.testing.expectEqual(@as(usize, 0), reqs[1].request.body.len);
    try std.testing.expect(reqs[1].request.body_complete);
}

test "zix http3 h3: request, a HEADERS without :path is null" {
    const headers = "0103" ++ "0000" ++ "d1";

    try std.testing.expect(parseRequest(&testHex("0b0005" ++ headers)) == null);
}

test "zix http3 h3: request, an overlong QPACK integer is null" {
    const headers = "010d" ++ "ff" ++ "ffffffffffffffffff7f" ++ "00d1";

    try std.testing.expect(parseRequest(&testHex("0b000f" ++ headers)) == null);
}

test "zix http3 h3: request, skipFrame walks the control frames" {
    try std.testing.expectEqual(@as(usize, 1), skipFrame(&testHex("01")).?);
    try std.testing.expectEqual(@as(usize, 5), skipFrame(&testHex(TEST_ACK)).?);
    try std.testing.expectEqual(@as(usize, 9), skipFrame(&testHex("1a0102030405060708")).?);
    try std.testing.expectEqual(@as(usize, 3), skipFrame(&testHex("1d0100" ++ "00")).?);
}

test "zix http3 h3: request, skipFrame on an unknown or cut frame is null" {
    try std.testing.expect(skipFrame(&testHex("21")) == null);
    try std.testing.expect(skipFrame(&testHex("1a0102")) == null);
    try std.testing.expect(skipFrame(&testHex("0700ff")) != null);
    try std.testing.expect(skipFrame(&testHex("07ffffffffffffffff")) == null);
}

test "zix http3 h3: request, an empty DATA frame is a whole body" {
    const decoded = parseRequest(&testHex("0b0013" ++ TEST_POST ++ "0000")).?;

    try std.testing.expectEqual(@as(usize, 0), decoded.body.len);
    try std.testing.expectEqual(@as(u64, 0), decoded.body_received);
    try std.testing.expect(decoded.body_complete);
}

test "zix http3 h3: request, trailers in the same packet keep the body whole" {
    const payload = testHex("0b0019" ++ TEST_POST ++ TEST_DATA_20 ++ "01020000");
    const decoded = parseRequest(&payload).?;

    try std.testing.expectEqualStrings("20", decoded.body);
    try std.testing.expectEqual(@as(u64, 2), decoded.body_received);
    try std.testing.expect(decoded.body_complete);
}

test "zix http3 h3: request, a body that fills the datagram is delivered whole" {
    const headers = testHex(TEST_POST);
    const body: [1000]u8 = @splat('z');
    var payload: [1100]u8 = undefined;
    var pos: usize = 0;
    payload[pos] = 0x0b;
    pos += 1;
    pos += varint.write(payload[pos..], 0);
    pos += varint.write(payload[pos..], headers.len + 1 + 2 + body.len);
    @memcpy(payload[pos..][0..headers.len], &headers);
    pos += headers.len;
    payload[pos] = 0x00;
    pos += 1;
    pos += varint.write(payload[pos..], body.len);
    @memcpy(payload[pos..][0..body.len], &body);
    pos += body.len;

    const decoded = parseRequest(payload[0..pos]).?;

    try std.testing.expectEqualSlices(u8, &body, decoded.body);
    try std.testing.expectEqual(@as(u64, body.len), decoded.body_received);
    try std.testing.expect(decoded.body_complete);
}

