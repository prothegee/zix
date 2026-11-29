//! ZIX Http3 h3 qpack
//!
//! ### file: src/zix/udp/http3/h3/qpack/qpack.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! QPACK header compression, static half (RFC 9204): the prefixed integer, the
//! static table, the QPACK stream types, and the Indexed and Literal with Name
//! Reference field lines.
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
// Private:

/// The static table as name and value pairs, indices 0 to 43 of RFC 9204 Appendix A.
const STATIC_PAIRS = [_][2][]const u8{
    .{ ":authority", "" },
    .{ ":path", "/" },
    .{ "age", "0" },
    .{ "content-disposition", "" },
    .{ "content-length", "0" },
    .{ "cookie", "" },
    .{ "date", "" },
    .{ "etag", "" },
    .{ "if-modified-since", "" },
    .{ "if-none-match", "" },
    .{ "last-modified", "" },
    .{ "link", "" },
    .{ "location", "" },
    .{ "referer", "" },
    .{ "set-cookie", "" },
    .{ ":method", "CONNECT" },
    .{ ":method", "DELETE" },
    .{ ":method", "GET" },
    .{ ":method", "HEAD" },
    .{ ":method", "OPTIONS" },
    .{ ":method", "POST" },
    .{ ":method", "PUT" },
    .{ ":scheme", "http" },
    .{ ":scheme", "https" },
    .{ ":status", "103" },
    .{ ":status", "200" },
    .{ ":status", "304" },
    .{ ":status", "404" },
    .{ ":status", "503" },
    .{ "accept", "*/*" },
    .{ "accept", "application/dns-message" },
    .{ "accept-encoding", "gzip, deflate, br" },
    .{ "accept-ranges", "bytes" },
    .{ "access-control-allow-headers", "cache-control" },
    .{ "access-control-allow-headers", "content-type" },
    .{ "access-control-allow-origin", "*" },
    .{ "cache-control", "max-age=0" },
    .{ "cache-control", "max-age=2592000" },
    .{ "cache-control", "max-age=604800" },
    .{ "cache-control", "no-cache" },
    .{ "cache-control", "no-store" },
    .{ "cache-control", "public, max-age=31536000" },
    .{ "content-encoding", "br" },
    .{ "content-encoding", "gzip" },
};

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The input ends inside the representation
    ZixHttp3_Qpack_Truncated,
    /// A prefixed integer past 2^63, more continuation bytes than any real value needs
    ZixHttp3_Qpack_IntegerOverflow,
    /// Not an Indexed Field Line
    ZixHttp3_Qpack_NotIndexed,
    /// Not a Literal Field Line with Name Reference
    ZixHttp3_Qpack_NotLiteralNameRef,
};

/// One decoded prefixed integer.
pub const IntResult = @import("IntResult.zig");

/// One field line.
pub const Field = @import("Field.zig");

/// The QPACK stream registry.
pub const StreamRegistry = @import("StreamRegistry.zig");

/// A decoded Indexed Field Line.
pub const IndexedFieldLine = @import("IndexedFieldLine.zig");

/// A decoded Literal Field Line with Name Reference.
pub const LiteralNameRef = @import("LiteralNameRef.zig");

/// The leading block of the RFC 9204 Appendix A static table (indices 0 to 43):
/// every pseudo field, accept-encoding (31), and content-encoding (42 br, 43 gzip).
/// Later entries are sent as literals with a name reference.
pub const STATIC_TABLE: [STATIC_PAIRS.len]Field = blk: {
    var table: [STATIC_PAIRS.len]Field = undefined;
    for (STATIC_PAIRS, 0..) |pair, index| {
        table[index] = .{
            .name = pair[0],
            .value = pair[1],
        };
    }

    break :blk table;
};

/// The QPACK encoder stream type (RFC 9204 4.2).
pub const ENCODER_STREAM_TYPE: u64 = 0x02;

/// The QPACK decoder stream type (RFC 9204 4.2).
pub const DECODER_STREAM_TYPE: u64 = 0x03;

/// Decode an N-bit prefixed integer (RFC 7541 5.1, QPACK 4.1.1).
///
/// Note:
/// - At most 9 continuation bytes are read (a 63-bit value). One more is
///   IntegerOverflow, the peer controls the input.
///
/// Param:
/// data - []const u8 (the input, from the prefix byte)
/// prefix_bits - u4 (the prefix width, 1 to 8)
///
/// Return:
/// - IntResult (value plus length)
/// - Error.ZixHttp3_Qpack_Truncated when the input ends inside the integer
/// - Error.ZixHttp3_Qpack_IntegerOverflow past 9 continuation bytes
pub fn decodePrefixedInt(data: []const u8, prefix_bits: u4) Error!IntResult {
    if (data.len == 0) return Error.ZixHttp3_Qpack_Truncated;

    const max: u64 = (@as(u64, 1) << prefix_bits) - 1;
    const first: u64 = data[0] & max;
    if (first < max) {
        return .{
            .value = first,
            .len = 1,
        };
    }

    var value: u64 = max;
    var len: usize = 1;
    var shift: u6 = 0;
    while (true) {
        if (len >= data.len) return Error.ZixHttp3_Qpack_Truncated;

        const byte = data[len];
        len += 1;
        value += @as(u64, byte & 0x7f) << shift;
        if (byte & 0x80 == 0) break;
        if (shift == 56) return Error.ZixHttp3_Qpack_IntegerOverflow;

        shift += 7;
    }

    return .{
        .value = value,
        .len = len,
    };
}

/// Encode an N-bit prefixed integer (RFC 7541 5.1).
///
/// Param:
/// out - []u8 (the destination, at most 11 bytes needed)
/// prefix_bits - u4 (the prefix width, 1 to 8)
/// high_bits - u8 (the bits above the prefix in the first byte)
/// value - u64 (the value)
///
/// Return:
/// - usize (the bytes written)
pub fn encodePrefixedInt(out: []u8, prefix_bits: u4, high_bits: u8, value: u64) usize {
    const max: u64 = (@as(u64, 1) << prefix_bits) - 1;
    if (value < max) {
        out[0] = high_bits | @as(u8, @intCast(value));

        return 1;
    }

    out[0] = high_bits | @as(u8, @intCast(max));
    var remaining = value - max;
    var index: usize = 1;
    while (remaining >= 128) {
        out[index] = @as(u8, @intCast(remaining % 128)) + 128;
        remaining /= 128;
        index += 1;
    }
    out[index] = @intCast(remaining);

    return index + 1;
}

/// Decode an Indexed Field Line (RFC 9204 4.5.2): '1', the T bit, a 6-bit index.
///
/// Param:
/// data - []const u8 (the input, from the line's first byte)
///
/// Return:
/// - IndexedFieldLine (table, index, length)
/// - Error.ZixHttp3_Qpack_NotIndexed when the first bit is 0
/// - Error.ZixHttp3_Qpack_Truncated or IntegerOverflow from the index
pub fn decodeIndexedFieldLine(data: []const u8) Error!IndexedFieldLine {
    if (data.len == 0) return Error.ZixHttp3_Qpack_Truncated;
    if (data[0] & 0x80 == 0) return Error.ZixHttp3_Qpack_NotIndexed;

    const int = try decodePrefixedInt(data, 6);

    return .{
        .static = data[0] & 0x40 != 0,
        .index = int.value,
        .len = int.len,
    };
}

/// Encode an Indexed Field Line into the static table (RFC 9204 4.5.2).
///
/// Param:
/// out - []u8 (the destination)
/// index - u64 (the static index)
///
/// Return:
/// - usize (the bytes written)
pub fn encodeStaticIndexedFieldLine(out: []u8, index: u64) usize {
    return encodePrefixedInt(out, 6, 0x80 | 0x40, index);
}

/// Decode a Literal Field Line with Name Reference (RFC 9204 4.5.4): '01', the N
/// and T bits, a 4-bit name index, then a 7-bit prefix string literal.
///
/// Param:
/// data - []const u8 (the input, from the line's first byte)
///
/// Return:
/// - LiteralNameRef (the value is a view into `data`)
/// - Error.ZixHttp3_Qpack_NotLiteralNameRef when the first bits are not '01'
/// - Error.ZixHttp3_Qpack_Truncated or IntegerOverflow on a cut line
pub fn decodeLiteralNameRef(data: []const u8) Error!LiteralNameRef {
    if (data.len == 0) return Error.ZixHttp3_Qpack_Truncated;
    if (data[0] & 0xc0 != 0x40) return Error.ZixHttp3_Qpack_NotLiteralNameRef;

    const name = try decodePrefixedInt(data, 4);
    var pos = name.len;
    if (pos >= data.len) return Error.ZixHttp3_Qpack_Truncated;

    const huffman = data[pos] & 0x80 != 0;
    const length = try decodePrefixedInt(data[pos..], 7);
    pos += length.len;
    if (length.value > data.len - pos) return Error.ZixHttp3_Qpack_Truncated;

    const end = pos + @as(usize, @intCast(length.value));

    return .{
        .static = data[0] & 0x10 != 0,
        .name_index = name.value,
        .value = data[pos..end],
        .huffman = huffman,
        .len = end,
    };
}

/// Encode a Literal Field Line with a static Name Reference (RFC 9204 4.5.4), the
/// value written as a plain literal. This is how a pair without its own static
/// entry is sent, e.g. `:status 413`.
///
/// Param:
/// out - []u8 (the destination)
/// name_index - u64 (the static entry whose name is used)
/// value - []const u8 (the value)
///
/// Return:
/// - usize (the bytes written)
pub fn encodeStaticLiteralNameRef(out: []u8, name_index: u64, value: []const u8) usize {
    var pos = encodePrefixedInt(out, 4, 0x40 | 0x10, name_index);
    pos += encodePrefixedInt(out[pos..], 7, 0x00, value.len);
    @memcpy(out[pos..][0..value.len], value);

    return pos + value.len;
}

/// Look up a static table entry.
///
/// Param:
/// index - u64 (the static index)
///
/// Return:
/// - ?Field (null past the table)
pub fn staticEntry(index: u64) ?Field {
    if (index >= STATIC_TABLE.len) return null;

    return STATIC_TABLE[@intCast(index)];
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

fn testFieldIs(field: Field, name: []const u8, value: []const u8) bool {
    return std.mem.eql(u8, field.name, name) and std.mem.eql(u8, field.value, value);
}

test "zix http3 h3 qpack: qpack, decodePrefixedInt follows RFC 7541 C.1" {
    try std.testing.expectEqual(@as(u64, 10), (try decodePrefixedInt(&testHex("0a"), 5)).value);
    try std.testing.expectEqual(@as(u64, 42), (try decodePrefixedInt(&testHex("2a"), 8)).value);

    const v1337 = try decodePrefixedInt(&testHex("1f9a0a"), 5);
    try std.testing.expectEqual(@as(u64, 1337), v1337.value);
    try std.testing.expectEqual(@as(usize, 3), v1337.len);
}

test "zix http3 h3 qpack: qpack, encodePrefixedInt follows RFC 7541 C.1" {
    var buf: [16]u8 = undefined;

    try std.testing.expectEqualSlices(
        u8,
        &testHex("0a"),
        buf[0..encodePrefixedInt(&buf, 5, 0, 10)],
    );
    try std.testing.expectEqualSlices(
        u8,
        &testHex("2a"),
        buf[0..encodePrefixedInt(&buf, 8, 0, 42)],
    );
    try std.testing.expectEqualSlices(
        u8,
        &testHex("1f9a0a"),
        buf[0..encodePrefixedInt(&buf, 5, 0, 1337)],
    );
}

test "zix http3 h3 qpack: qpack, a 62-bit value round trips" {
    var buf: [16]u8 = undefined;
    const big: u64 = (1 << 62) - 1;
    const back = try decodePrefixedInt(buf[0..encodePrefixedInt(&buf, 5, 0, big)], 5);

    try std.testing.expectEqual(big, back.value);
}

test "zix http3 h3 qpack: qpack, a cut continuation is Truncated" {
    try std.testing.expectError(
        Error.ZixHttp3_Qpack_Truncated,
        decodePrefixedInt(&testHex("1f9a"), 5),
    );
    try std.testing.expectError(Error.ZixHttp3_Qpack_Truncated, decodePrefixedInt("", 5));
}

test "zix http3 h3 qpack: qpack, ten continuation bytes are IntegerOverflow" {
    const long = testHex("1fffffffffffffffffff7f");

    try std.testing.expectError(
        Error.ZixHttp3_Qpack_IntegerOverflow,
        decodePrefixedInt(&long, 5),
    );
}

test "zix http3 h3 qpack: qpack, the static table follows RFC 9204 Appendix A" {
    try std.testing.expect(testFieldIs(STATIC_TABLE[0], ":authority", ""));
    try std.testing.expect(testFieldIs(STATIC_TABLE[17], ":method", "GET"));
    try std.testing.expect(testFieldIs(STATIC_TABLE[23], ":scheme", "https"));
    try std.testing.expect(testFieldIs(STATIC_TABLE[25], ":status", "200"));
    try std.testing.expect(
        testFieldIs(staticEntry(31).?, "accept-encoding", "gzip, deflate, br"),
    );
    try std.testing.expect(testFieldIs(staticEntry(43).?, "content-encoding", "gzip"));
}

test "zix http3 h3 qpack: qpack, staticEntry past the table is null" {
    try std.testing.expect(staticEntry(44) == null);
    try std.testing.expect(staticEntry(1 << 62) == null);
}

test "zix http3 h3 qpack: qpack, decodeIndexedFieldLine reads static entries" {
    const path = try decodeIndexedFieldLine(&testHex("c1"));
    const status = try decodeIndexedFieldLine(&testHex("d9"));

    try std.testing.expect(path.static);
    try std.testing.expect(testFieldIs(STATIC_TABLE[path.index], ":path", "/"));
    try std.testing.expect(testFieldIs(STATIC_TABLE[status.index], ":status", "200"));
}

test "zix http3 h3 qpack: qpack, a literal first bit is NotIndexed" {
    try std.testing.expectError(
        Error.ZixHttp3_Qpack_NotIndexed,
        decodeIndexedFieldLine(&testHex("51")),
    );
}

test "zix http3 h3 qpack: qpack, encodeStaticIndexedFieldLine writes the index" {
    var buf: [16]u8 = undefined;

    try std.testing.expectEqualSlices(
        u8,
        &testHex("d9"),
        buf[0..encodeStaticIndexedFieldLine(&buf, 25)],
    );
}

test "zix http3 h3 qpack: qpack, decodeLiteralNameRef reads the value" {
    const line = try decodeLiteralNameRef(&testHex("500b6578616d706c652e636f6d"));

    try std.testing.expect(line.static);
    try std.testing.expect(!line.huffman);
    try std.testing.expectEqualStrings(":authority", STATIC_TABLE[line.name_index].name);
    try std.testing.expectEqualStrings("example.com", line.value);
}

test "zix http3 h3 qpack: qpack, a value past the input is Truncated" {
    try std.testing.expectError(
        Error.ZixHttp3_Qpack_Truncated,
        decodeLiteralNameRef(&testHex("500b6578")),
    );
}

test "zix http3 h3 qpack: qpack, an indexed first byte is NotLiteralNameRef" {
    try std.testing.expectError(
        Error.ZixHttp3_Qpack_NotLiteralNameRef,
        decodeLiteralNameRef(&testHex("d9")),
    );
}

test "zix http3 h3 qpack: qpack, encodeStaticLiteralNameRef round trips" {
    var buf: [32]u8 = undefined;
    const len = encodeStaticLiteralNameRef(&buf, 24, "413");
    const line = try decodeLiteralNameRef(buf[0..len]);

    try std.testing.expectEqualStrings(":status", STATIC_TABLE[line.name_index].name);
    try std.testing.expectEqualStrings("413", line.value);
    try std.testing.expectEqual(len, line.len);
}

test "zix http3 h3 qpack: qpack, encodeStaticLiteralNameRef writes RFC 9204 bytes" {
    var buf: [32]u8 = undefined;
    const len = encodeStaticLiteralNameRef(&buf, 0, "example.com");

    try std.testing.expectEqualSlices(u8, &testHex("500b6578616d706c652e636f6d"), buf[0..len]);
}

