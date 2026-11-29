//! ZIX Http3 h3 response
//!
//! ### file: src/zix/udp/http3/h3/response.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! 1-RTT response framing (RFC 9114): the server control stream with SETTINGS,
//! HEADERS with a QPACK static :status, DATA, and the ACK and credit frames around
//! them.
//!
//! ### note:
//!
//! Static table only, so the field section prefix is Required Insert Count 0 and
//! Base 0.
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

// --------------------------------------------------------- //
// Private:

/// The server's control stream ID (RFC 9000 2.1: server uni IDs are 3, 7, ...).
const SERVER_CONTROL_STREAM: u64 = 3;

/// The static entry named `:status`, borrowed by a status without its own entry.
const STATUS_NAME_INDEX: u64 = 24;

/// The content-encoding field line for `encoding`, nothing for identity.
fn contentEncodingFieldLine(out: []u8, encoding: ContentEncoding) usize {
    const index: u64 = switch (encoding) {
        .identity => return 0,
        .br => 42,
        .gzip => 43,
    };

    return qpack.encodeStaticIndexedFieldLine(out, index);
}

/// Keep a status inside the three digits HTTP defines (RFC 9110 15). Anything else
/// is sent as 500.
fn clampStatus(status: u16) u16 {
    return if (status >= 100 and status <= 599) status else 500;
}

/// The `:status` field line: one indexed byte for static entries 24 to 28, else a
/// literal with the `:status` name, so an unlisted status never reads as 200.
fn statusFieldLine(out: []u8, status: u16) usize {
    const index: u64 = switch (status) {
        103 => 24,
        200 => 25,
        304 => 26,
        404 => 27,
        503 => 28,
        else => {
            const code = clampStatus(status);
            const digits = [3]u8{
                @intCast('0' + code / 100),
                @intCast('0' + code / 10 % 10),
                @intCast('0' + code % 10),
            };

            return qpack.encodeStaticLiteralNameRef(out, STATUS_NAME_INDEX, &digits);
        },
    };

    return qpack.encodeStaticIndexedFieldLine(out, index);
}

/// The HEADERS field section: Required Insert Count 0, Base 0, `:status`, and the
/// optional content-encoding. 16 bytes always hold it.
fn fieldSection(out: *[16]u8, status: u16, encoding: ContentEncoding) usize {
    out[0] = 0x00;
    out[1] = 0x00;

    var len: usize = 2;
    len += statusFieldLine(out[len..], status);
    len += contentEncodingFieldLine(out[len..], encoding);

    return len;
}

// --------------------------------------------------------- //
// Public:

/// The content coding of a response body.
pub const ContentEncoding = @import("../content_encoding.zig").ContentEncoding;

/// The one-shot frames a response packet carries.
pub const Framing = @import("Framing.zig");

/// Write a STREAM frame (RFC 9000 19.8) at offset 0 with an explicit length.
///
/// Param:
/// out - []u8 (the packet payload)
/// pos - *usize (where to write, moved past the frame)
/// stream_id - u64 (the stream ID)
/// fin - bool (whether the frame ends the stream)
/// data - []const u8 (the stream bytes)
///
/// Return:
/// - bool (false when it does not fit, nothing written, `pos` unchanged)
pub fn writeStreamFrame(
    out: []u8,
    pos: *usize,
    stream_id: u64,
    fin: bool,
    data: []const u8,
) bool {
    const frame_len = 1 + varint.encodedLen(stream_id) + varint.encodedLen(data.len) + data.len;
    if (pos.* > out.len or frame_len > out.len - pos.*) return false;

    out[pos.*] = 0x0a | @as(u8, if (fin) 0x01 else 0x00);
    pos.* += 1;
    pos.* += varint.write(out[pos.*..], stream_id);
    pos.* += varint.write(out[pos.*..], data.len);
    @memcpy(out[pos.*..][0..data.len], data);
    pos.* += data.len;

    return true;
}

/// Build the request stream content: a HEADERS frame then a DATA frame with the
/// body (RFC 9114 7.2.1, 7.2.2).
///
/// Param:
/// out - []u8 (the destination)
/// status - u16 (the HTTP status)
/// content_encoding - ContentEncoding (the body coding)
/// body - []const u8 (the body)
///
/// Return:
/// - ?usize (the bytes written, null when it does not fit)
pub fn buildRequestStreamContent(
    out: []u8,
    status: u16,
    content_encoding: ContentEncoding,
    body: []const u8,
) ?usize {
    var fields: [16]u8 = undefined;
    const fields_len = fieldSection(&fields, status, content_encoding);

    const headers_len = 1 + varint.encodedLen(fields_len) + fields_len;
    const data_len = 1 + varint.encodedLen(body.len) + body.len;
    if (headers_len + data_len > out.len) return null;

    var pos: usize = 0;
    out[pos] = 0x01;
    pos += 1;
    pos += varint.write(out[pos..], fields_len);
    @memcpy(out[pos..][0..fields_len], fields[0..fields_len]);
    pos += fields_len;

    out[pos] = 0x00;
    pos += 1;
    pos += varint.write(out[pos..], body.len);
    @memcpy(out[pos..][0..body.len], body);

    return pos + body.len;
}

/// Build the response stream prefix: the HEADERS frame and the DATA frame header.
/// The body is streamed from the handler's slice, not copied.
///
/// Param:
/// out - []u8 (the destination)
/// status - u16 (the HTTP status)
/// content_encoding - ContentEncoding (the body coding)
/// body_len - usize (the body length the DATA header declares)
///
/// Return:
/// - ?usize (the prefix length, null when it does not fit)
pub fn buildStreamPrefix(
    out: []u8,
    status: u16,
    content_encoding: ContentEncoding,
    body_len: usize,
) ?usize {
    var fields: [16]u8 = undefined;
    const fields_len = fieldSection(&fields, status, content_encoding);

    const headers_len = 1 + varint.encodedLen(fields_len) + fields_len;
    const data_header_len = 1 + varint.encodedLen(body_len);
    if (headers_len + data_header_len > out.len) return null;

    var pos: usize = 0;
    out[pos] = 0x01;
    pos += 1;
    pos += varint.write(out[pos..], fields_len);
    @memcpy(out[pos..][0..fields_len], fields[0..fields_len]);
    pos += fields_len;

    out[pos] = 0x00;
    pos += 1;

    return pos + varint.write(out[pos..], body_len);
}

/// Build an ACK frame for packets 0 to `largest`, one range (RFC 9000 19.3).
///
/// Param:
/// out - []u8 (the destination)
/// ack_largest - ?u64 (the largest packet number, null for no ACK)
///
/// Return:
/// - usize (the bytes written, 0 for null or when it does not fit)
pub fn buildAck(out: []u8, ack_largest: ?u64) usize {
    const largest = ack_largest orelse return 0;

    const ack_len = 1 + varint.encodedLen(largest) + 1 + 1 + varint.encodedLen(largest);
    if (ack_len > out.len) return 0;

    var pos: usize = 0;
    out[pos] = 0x02;
    pos += 1;
    pos += varint.write(out[pos..], largest);
    pos += varint.write(out[pos..], 0);
    pos += varint.write(out[pos..], 0);

    return pos + varint.write(out[pos..], largest);
}

/// Build an ACK frame (RFC 9000 19.3) from a received window, with a range for
/// each hole so the client resends a lost packet.
///
/// Note:
/// - Bit i of `mask` set means packet (largest - i) arrived. Bit 0 must be set.
/// - Ranges that do not fit are left out, the count says how many were written.
///
/// Param:
/// out - []u8 (the destination, at least 32 bytes)
/// largest - u64 (the largest packet number)
/// mask - u64 (the received window)
///
/// Return:
/// - usize (the bytes written, 0 when bit 0 is clear or `out` is too small)
pub fn buildAckRanges(out: []u8, largest: u64, mask: u64) usize {
    if (mask & 1 == 0 or out.len < 32) return 0;

    var pos: usize = 0;
    out[pos] = 0x02;
    pos += 1;
    pos += varint.write(out[pos..], largest);
    pos += varint.write(out[pos..], 0);

    const range_count_pos = pos;
    pos += 1;

    var bit: usize = 1;
    var first_range: u64 = 0;
    while (bit < 64 and (mask >> @intCast(bit)) & 1 == 1) : (bit += 1) first_range += 1;
    pos += varint.write(out[pos..], first_range);

    var range_count: u8 = 0;
    while (bit < 64) {
        var gap: u64 = 0;
        while (bit < 64 and (mask >> @intCast(bit)) & 1 == 0) : (bit += 1) gap += 1;
        if (bit >= 64) break;

        var run: u64 = 0;
        while (bit < 64 and (mask >> @intCast(bit)) & 1 == 1) : (bit += 1) run += 1;

        if (pos + 16 > out.len) break;

        pos += varint.write(out[pos..], gap - 1);
        pos += varint.write(out[pos..], run - 1);
        range_count += 1;
    }

    out[range_count_pos] = range_count;

    return pos;
}

/// Build a MAX_STREAMS frame for bidi streams (RFC 9000 19.11, type 0x12).
///
/// Param:
/// out - []u8 (the destination)
/// max_streams - u64 (the new cumulative limit)
///
/// Return:
/// - usize (the bytes written, 0 when it does not fit)
pub fn buildMaxStreams(out: []u8, max_streams: u64) usize {
    if (1 + varint.encodedLen(max_streams) > out.len) return 0;

    out[0] = 0x12;

    return 1 + varint.write(out[1..], max_streams);
}

/// Build a MAX_DATA frame (RFC 9000 19.9, type 0x10).
///
/// Param:
/// out - []u8 (the destination)
/// max_data - u64 (the new cumulative connection limit)
///
/// Return:
/// - usize (the bytes written, 0 when it does not fit)
pub fn buildMaxData(out: []u8, max_data: u64) usize {
    if (1 + varint.encodedLen(max_data) > out.len) return 0;

    out[0] = 0x10;

    return 1 + varint.write(out[1..], max_data);
}

/// Build a MAX_STREAM_DATA frame (RFC 9000 19.10, type 0x11).
///
/// Param:
/// out - []u8 (the destination)
/// stream_id - u64 (the stream being extended)
/// max_stream_data - u64 (the new cumulative limit, an absolute offset)
///
/// Return:
/// - usize (the bytes written, 0 when it does not fit)
pub fn buildMaxStreamData(out: []u8, stream_id: u64, max_stream_data: u64) usize {
    const frame_len = 1 + varint.encodedLen(stream_id) + varint.encodedLen(max_stream_data);
    if (frame_len > out.len) return 0;

    out[0] = 0x11;
    var pos: usize = 1;
    pos += varint.write(out[pos..], stream_id);

    return pos + varint.write(out[pos..], max_stream_data);
}

/// Build the 1-RTT payload of one HTTP/3 response on `stream_id`.
///
/// Note:
/// - The umbrella builder sends identity. The serve path composes the lower
///   builders directly for coded or multi-packet bodies.
///
/// Param:
/// out - []u8 (the payload, sealed by the caller)
/// stream_id - u64 (the request's client bidi stream)
/// status - u16 (the HTTP status)
/// body - []const u8 (the body)
/// ack_largest - ?u64 (the largest packet to acknowledge, null for no ACK)
/// framing - Framing (the one-shot and terminal frames)
///
/// Return:
/// - ?usize (the bytes written, null when it does not fit one packet)
pub fn buildResponse(
    out: []u8,
    stream_id: u64,
    status: u16,
    body: []const u8,
    ack_largest: ?u64,
    framing: Framing,
) ?usize {
    var pos: usize = buildAck(out, ack_largest);

    if (framing.handshake_done) {
        if (pos + 1 > out.len) return null;

        out[pos] = 0x1e;
        pos += 1;
    }

    if (framing.control) {
        const control_content = [_]u8{ 0x00, 0x04, 0x00 };
        if (!writeStreamFrame(out, &pos, SERVER_CONTROL_STREAM, false, &control_content)) {
            return null;
        }
    }

    if (framing.max_streams_bidi) |max_streams| {
        const written = buildMaxStreams(out[pos..], max_streams);
        if (written == 0) return null;

        pos += written;
    }

    if (framing.max_data) |max_data| {
        const written = buildMaxData(out[pos..], max_data);
        if (written == 0) return null;

        pos += written;
    }

    var content: [1024]u8 = undefined;
    const content_len = buildRequestStreamContent(&content, status, .identity, body) orelse
        return null;
    if (!writeStreamFrame(out, &pos, stream_id, true, content[0..content_len])) return null;

    if (framing.close) {
        const close_len = 1 + varint.encodedLen(0x0100) + varint.encodedLen(0);
        if (pos + close_len > out.len) return null;

        out[pos] = 0x1d;
        pos += 1;
        pos += varint.write(out[pos..], 0x0100);
        pos += varint.write(out[pos..], 0);
    }

    return pos;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

/// The field section of built request stream content, past the HEADERS type and
/// its one-byte length.
fn testFieldSection(content: []const u8) []const u8 {
    return content[2 .. 2 + content[1]];
}

fn testHas(haystack: []const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, haystack, needle) != null;
}

test "zix http3 h3: response, carries SETTINGS and a HEADERS DATA reply" {
    var out: [1024]u8 = undefined;
    const len = buildResponse(&out, 0, 200, "hi", null, .{}).?;
    const payload = out[0..len];

    try std.testing.expectEqual(@as(u8, 0x1e), payload[0]);
    try std.testing.expectEqualSlices(
        u8,
        &.{ 0x0a, 0x03, 0x03, 0x00, 0x04, 0x00 },
        payload[1..7],
    );
    try std.testing.expectEqual(@as(u8, 0x0b), payload[7]);
    try std.testing.expect(testHas(payload, &.{ 0x01, 0x03, 0x00, 0x00, 0xd9 }));
    try std.testing.expect(testHas(payload, "hi"));
}

test "zix http3 h3: response, ACK leads and CONNECTION_CLOSE follows" {
    var out: [1024]u8 = undefined;
    const len = buildResponse(&out, 0, 200, "hi", 3, .{
        .close = true,
    }).?;
    const payload = out[0..len];

    try std.testing.expectEqualSlices(u8, &.{ 0x02, 0x03, 0x00, 0x00, 0x03 }, payload[0..5]);
    try std.testing.expect(testHas(payload, &.{ 0x1d, 0x41, 0x00, 0x00 }));
}

test "zix http3 h3: response, lean framing carries only the request stream" {
    var out: [1024]u8 = undefined;
    const len = buildResponse(&out, 4, 200, "hi", null, .{
        .handshake_done = false,
        .control = false,
    }).?;
    const payload = out[0..len];

    try std.testing.expectEqual(@as(u8, 0x0b), payload[0]);
    try std.testing.expectEqual(@as(u8, 4), payload[1]);
    try std.testing.expect(!testHas(payload, &.{0x1e}));
}

test "zix http3 h3: response, buildAckRanges writes a range per hole" {
    var out: [64]u8 = undefined;

    const contiguous = buildAckRanges(&out, 5, 0b111111);
    try std.testing.expectEqualSlices(
        u8,
        &.{ 0x02, 0x05, 0x00, 0x00, 0x05 },
        out[0..contiguous],
    );
    const holed = buildAckRanges(&out, 5, 0b111101);
    try std.testing.expectEqualSlices(
        u8,
        &.{ 0x02, 0x05, 0x00, 0x01, 0x00, 0x00, 0x03 },
        out[0..holed],
    );
    const lone = buildAckRanges(&out, 9, 1);
    try std.testing.expectEqualSlices(u8, &.{ 0x02, 0x09, 0x00, 0x00, 0x00 }, out[0..lone]);
}

test "zix http3 h3: response, buildAckRanges without the largest bit writes nothing" {
    var out: [64]u8 = undefined;

    try std.testing.expectEqual(@as(usize, 0), buildAckRanges(&out, 5, 0b110));
}

test "zix http3 h3: response, buildAckRanges below 32 bytes writes nothing" {
    var out: [31]u8 = undefined;

    try std.testing.expectEqual(@as(usize, 0), buildAckRanges(&out, 5, 1));
}

test "zix http3 h3: response, buildAckRanges fits 31 ranges" {
    var out: [128]u8 = undefined;
    const len = buildAckRanges(&out, 63, 0x5555555555555555);

    try std.testing.expectEqual(@as(u8, 31), out[3]);
    try std.testing.expectEqual(@as(usize, 5 + 31 * 2), len);
}

test "zix http3 h3: response, buildAckRanges past the buffer stops inside it" {
    var out: [40]u8 = undefined;
    const len = buildAckRanges(&out, 63, 0x5555555555555555);

    try std.testing.expect(len <= out.len);
    try std.testing.expectEqual(@as(usize, 5 + @as(usize, out[3]) * 2), len);
    try std.testing.expect(out[3] < 31);
}

test "zix http3 h3: response, buildAck past the buffer writes nothing" {
    var out: [4]u8 = undefined;

    try std.testing.expectEqual(@as(usize, 0), buildAck(&out, 3));
    try std.testing.expectEqual(@as(usize, 0), buildAck(&out, null));
}

test "zix http3 h3: response, buildMaxStreams rides the response" {
    var frame: [8]u8 = undefined;
    var tiny: [1]u8 = undefined;
    var out: [1024]u8 = undefined;

    const len = buildMaxStreams(&frame, 192);
    try std.testing.expectEqualSlices(u8, &.{ 0x12, 0x40, 0xc0 }, frame[0..len]);
    try std.testing.expectEqual(@as(usize, 0), buildMaxStreams(&tiny, 192));

    const with = buildResponse(&out, 4, 200, "hi", null, .{
        .handshake_done = false,
        .control = false,
        .max_streams_bidi = 192,
    }).?;
    try std.testing.expect(testHas(out[0..with], &.{ 0x12, 0x40, 0xc0 }));
}

test "zix http3 h3: response, buildMaxData rides the response" {
    var frame: [8]u8 = undefined;
    var tiny: [1]u8 = undefined;
    var out: [1024]u8 = undefined;

    const len = buildMaxData(&frame, 192);
    try std.testing.expectEqualSlices(u8, &.{ 0x10, 0x40, 0xc0 }, frame[0..len]);
    try std.testing.expectEqual(@as(usize, 0), buildMaxData(&tiny, 192));

    const with = buildResponse(&out, 4, 200, "hi", null, .{
        .handshake_done = false,
        .control = false,
        .max_data = 192,
    }).?;
    try std.testing.expect(testHas(out[0..with], &.{ 0x10, 0x40, 0xc0 }));
}

test "zix http3 h3: response, a lean response carries no credit frame" {
    var out: [1024]u8 = undefined;
    const len = buildResponse(&out, 4, 200, "hi", null, .{
        .handshake_done = false,
        .control = false,
    }).?;

    try std.testing.expect(!testHas(out[0..len], &.{0x12}));
    try std.testing.expect(!testHas(out[0..len], &.{0x10}));
}

test "zix http3 h3: response, a body past the buffer is null" {
    const big: [4096]u8 = @splat('x');
    const small: [16]u8 = @splat('y');
    var out: [2048]u8 = undefined;
    var content: [1024]u8 = undefined;

    try std.testing.expect(buildResponse(&out, 0, 200, &big, null, .{}) == null);
    try std.testing.expect(buildRequestStreamContent(&content, 200, .identity, &big) == null);
    try std.testing.expect(buildResponse(&out, 0, 200, &small, null, .{}) != null);
}

test "zix http3 h3: response, a tiny buffer is null" {
    var out: [4]u8 = undefined;

    try std.testing.expect(buildResponse(&out, 0, 200, "hi", 3, .{}) == null);
    try std.testing.expect(buildStreamPrefix(&out, 200, .identity, 2) == null);
}

test "zix http3 h3: response, buildStreamPrefix sizes the DATA header to the body" {
    var out: [32]u8 = undefined;
    const len = buildStreamPrefix(&out, 200, .identity, 200000).?;

    try std.testing.expectEqualSlices(u8, &.{ 0x01, 0x03, 0x00, 0x00, 0xd9 }, out[0..5]);
    try std.testing.expectEqualSlices(u8, &.{ 0x00, 0x80, 0x03, 0x0d, 0x40 }, out[5..len]);
}

test "zix http3 h3: response, content-encoding is one indexed field line" {
    var out: [32]u8 = undefined;
    var content: [64]u8 = undefined;

    const br_len = buildStreamPrefix(&out, 200, .br, 200000).?;
    try std.testing.expectEqualSlices(u8, &.{ 0x01, 0x04, 0x00, 0x00, 0xd9, 0xea }, out[0..6]);
    const gzip_len = buildRequestStreamContent(&content, 200, .gzip, "hi").?;
    try std.testing.expectEqualSlices(
        u8,
        &.{ 0x01, 0x04, 0x00, 0x00, 0xd9, 0xeb },
        content[0..6],
    );
    try std.testing.expect(testHas(content[0..gzip_len], "hi"));
    const identity_len = buildStreamPrefix(&out, 200, .identity, 200000).?;
    try std.testing.expectEqual(br_len - 1, identity_len);
}

test "zix http3 h3: response, an unlisted status is a literal, never 200" {
    var content: [64]u8 = undefined;
    const len = buildRequestStreamContent(&content, 413, .identity, "").?;
    const fields = testFieldSection(content[0..len]);
    const literal = try qpack.decodeLiteralNameRef(fields[2..]);

    try std.testing.expectEqualSlices(u8, &.{ 0x00, 0x00 }, fields[0..2]);
    try std.testing.expect(literal.static);
    try std.testing.expect(!literal.huffman);
    try std.testing.expectEqualStrings(":status", qpack.staticEntry(literal.name_index).?.name);
    try std.testing.expectEqualStrings("413", literal.value);
}

test "zix http3 h3: response, static statuses stay one indexed byte" {
    var content: [64]u8 = undefined;
    const ok_len = buildRequestStreamContent(&content, 200, .identity, "").?;
    try std.testing.expectEqualSlices(
        u8,
        &.{ 0x00, 0x00, 0xd9 },
        testFieldSection(content[0..ok_len]),
    );

    const missing_len = buildRequestStreamContent(&content, 404, .identity, "").?;
    try std.testing.expectEqualSlices(
        u8,
        &.{ 0x00, 0x00, 0xdb },
        testFieldSection(content[0..missing_len]),
    );
}

test "zix http3 h3: response, a status outside 100 to 599 is sent as 500" {
    var content: [64]u8 = undefined;
    const high_len = buildRequestStreamContent(&content, 9999, .identity, "").?;
    const high = try qpack.decodeLiteralNameRef(testFieldSection(content[0..high_len])[2..]);
    try std.testing.expectEqualStrings("500", high.value);

    const zero_len = buildRequestStreamContent(&content, 0, .identity, "").?;
    const zero = try qpack.decodeLiteralNameRef(testFieldSection(content[0..zero_len])[2..]);
    try std.testing.expectEqualStrings("500", zero.value);
}

test "zix http3 h3: response, buildStreamPrefix spells an unlisted status out" {
    var out: [64]u8 = undefined;
    const len = buildStreamPrefix(&out, 413, .identity, 200000).?;
    const literal = try qpack.decodeLiteralNameRef(testFieldSection(out[0..len])[2..]);

    try std.testing.expectEqualStrings("413", literal.value);
}

test "zix http3 h3: response, buildMaxStreamData raises one stream's limit" {
    var out: [16]u8 = undefined;
    var tiny: [3]u8 = undefined;
    const len = buildMaxStreamData(&out, 0, 300000);

    try std.testing.expectEqualSlices(u8, &.{ 0x11, 0x00, 0x80, 0x04, 0x93, 0xe0 }, out[0..len]);
    try std.testing.expectEqual(@as(usize, 0), buildMaxStreamData(&tiny, 0, 300000));
}

test "zix http3 h3: response, writeStreamFrame past the buffer writes nothing" {
    var out: [8]u8 = undefined;
    var pos: usize = 0;
    const data = [_]u8{ 1, 2, 3, 4, 5, 6, 7, 8 };

    try std.testing.expect(!writeStreamFrame(&out, &pos, 0, true, &data));
    try std.testing.expectEqual(@as(usize, 0), pos);
}

test "zix http3 h3: response, writeStreamFrame with pos past the buffer writes nothing" {
    var out: [8]u8 = undefined;
    var pos: usize = 9;

    try std.testing.expect(!writeStreamFrame(&out, &pos, 0, true, ""));
    try std.testing.expectEqual(@as(usize, 9), pos);
}

