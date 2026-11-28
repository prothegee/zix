//! ZIX Http3 quic transport params
//!
//! ### file: src/zix/udp/http3/quic/transport_params.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Client transport parameter parsing (RFC 9000 18): finds the
//! quic_transport_parameters extension in a ClientHello and pulls out the limits
//! the response path needs.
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

/// A parameter's integer value, one varint (RFC 9000 18.1). Null when malformed.
fn varintValue(value: []const u8) ?u64 {
    const parsed = varint.read(value) catch |err| switch (err) {
        error.ZixHttp3_Varint_Truncated => return null,
    };

    return parsed.value;
}

/// Walk a ClientHello (RFC 8446 4.1.2) to its extensions and return the body of
/// `want_type`. Null when the message is malformed or the extension is absent.
fn findExtension(client_hello: []const u8, want_type: u16) ?[]const u8 {
    if (client_hello.len < 4 or client_hello[0] != 0x01) return null;

    var pos: usize = 4 + 2 + 32;
    if (pos >= client_hello.len) return null;

    const sid_len = client_hello[pos];
    pos += 1 + sid_len;
    if (pos + 2 > client_hello.len) return null;

    const cs_len = std.mem.readInt(u16, client_hello[pos..][0..2], .big);
    pos += 2 + cs_len;
    if (pos + 1 > client_hello.len) return null;

    const cm_len = client_hello[pos];
    pos += 1 + cm_len;
    if (pos + 2 > client_hello.len) return null;

    const ext_total = std.mem.readInt(u16, client_hello[pos..][0..2], .big);
    pos += 2;
    const ext_end = pos + ext_total;
    if (ext_end > client_hello.len) return null;

    while (pos + 4 <= ext_end) {
        const ext_type = std.mem.readInt(u16, client_hello[pos..][0..2], .big);
        const ext_len = std.mem.readInt(u16, client_hello[pos + 2 ..][0..2], .big);
        pos += 4;
        if (pos + ext_len > ext_end) return null;
        if (ext_type == want_type) return client_hello[pos .. pos + ext_len];

        pos += ext_len;
    }

    return null;
}

// --------------------------------------------------------- //
// Public:

/// The client transport parameters the response path needs.
pub const TransportParams = @import("TransportParams.zig");

/// The quic_transport_parameters TLS extension type (RFC 9001 8.2).
pub const EXTENSION_TYPE: u16 = 0x0039;

/// The smallest max_udp_payload_size an endpoint may advertise (RFC 9000 18.2).
pub const MIN_UDP_PAYLOAD_SIZE: u64 = 1200;

/// The max_udp_payload_size when a peer advertises none (RFC 9000 18.2).
pub const DEFAULT_MAX_UDP_PAYLOAD_SIZE: u64 = 65527;

/// Parse the quic_transport_parameters body (RFC 9000 18.1): varint id, varint
/// length, value. Unknown ids are skipped, a malformed entry ends the walk.
///
/// Note:
/// - max_udp_payload_size below 1200 and ack_delay_exponent above 20 are transport
///   errors. They are clamped instead, a minimal client is likelier than a hostile one.
///
/// Param:
/// ext_body - []const u8 (the extension body)
///
/// Return:
/// - TransportParams (absent parameters keep their defaults)
pub fn parse(ext_body: []const u8) TransportParams {
    var params: TransportParams = .{};
    var pos: usize = 0;
    while (pos < ext_body.len) {
        const id = varint.read(ext_body[pos..]) catch |err| switch (err) {
            error.ZixHttp3_Varint_Truncated => break,
        };
        pos += id.len;

        const length = varint.read(ext_body[pos..]) catch |err| switch (err) {
            error.ZixHttp3_Varint_Truncated => break,
        };
        pos += length.len;
        if (length.value > ext_body.len - pos) break;

        const value = ext_body[pos .. pos + @as(usize, @intCast(length.value))];
        pos += value.len;

        switch (id.value) {
            0x03 => if (varintValue(value)) |size| {
                params.max_udp_payload_size = @max(size, MIN_UDP_PAYLOAD_SIZE);
            },
            0x04 => if (varintValue(value)) |limit| {
                params.initial_max_data = limit;
            },
            0x05 => if (varintValue(value)) |limit| {
                params.initial_max_stream_data_bidi_local = limit;
            },
            0x0a => if (varintValue(value)) |exponent| {
                params.ack_delay_exponent = @intCast(@min(exponent, 20));
            },
            else => {},
        }
    }

    return params;
}

/// Find and parse the client's quic_transport_parameters in a ClientHello.
///
/// Param:
/// client_hello - []const u8 (the whole handshake message, header included)
///
/// Return:
/// - ?TransportParams (null when the message is malformed or has no extension)
pub fn fromClientHello(client_hello: []const u8) ?TransportParams {
    const ext = findExtension(client_hello, EXTENSION_TYPE) orelse return null;

    return parse(ext);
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

/// A 32-byte all-zero random, as hex.
const TEST_RANDOM = "0000000000000000000000000000000000000000000000000000000000000000";

test "zix http3 quic: transport params, parse reads the two flow limits" {
    const body = testHex("040480100000" ++ "050480040000" ++ "08024064");
    const params = parse(&body);

    try std.testing.expectEqual(@as(u64, 1048576), params.initial_max_data);
    try std.testing.expectEqual(@as(u64, 262144), params.initial_max_stream_data_bidi_local);
}

test "zix http3 quic: transport params, parse keeps the defaults of absent ids" {
    const params = parse(&testHex("040480100000"));

    try std.testing.expectEqual(@as(u64, 0), params.initial_max_stream_data_bidi_local);
    try std.testing.expectEqual(@as(u6, 3), params.ack_delay_exponent);
    try std.testing.expectEqual(DEFAULT_MAX_UDP_PAYLOAD_SIZE, params.max_udp_payload_size);
}

test "zix http3 quic: transport params, parse reads max_udp_payload_size" {
    const params = parse(&testHex("030480002000"));

    try std.testing.expectEqual(@as(u64, 8192), params.max_udp_payload_size);
}

test "zix http3 quic: transport params, max_udp_payload_size below 1200 is clamped" {
    const params = parse(&testHex("03024200"));

    try std.testing.expectEqual(MIN_UDP_PAYLOAD_SIZE, params.max_udp_payload_size);
}

test "zix http3 quic: transport params, ack_delay_exponent past 20 is clamped" {
    try std.testing.expectEqual(@as(u6, 6), parse(&testHex("0a0106")).ack_delay_exponent);
    try std.testing.expectEqual(@as(u6, 20), parse(&testHex("0a024064")).ack_delay_exponent);
}

test "zix http3 quic: transport params, max_ack_delay does not set the exponent" {
    try std.testing.expectEqual(@as(u6, 3), parse(&testHex("0b0106")).ack_delay_exponent);
}

test "zix http3 quic: transport params, a length past the body ends the walk" {
    const params = parse(&testHex("040480100000" ++ "05ff"));

    try std.testing.expectEqual(@as(u64, 1048576), params.initial_max_data);
    try std.testing.expectEqual(@as(u64, 0), params.initial_max_stream_data_bidi_local);
}

test "zix http3 quic: transport params, a huge length does not overflow" {
    const params = parse(&testHex("04" ++ "ffffffffffffffff" ++ "00"));

    try std.testing.expectEqual(@as(u64, 0), params.initial_max_data);
}

test "zix http3 quic: transport params, fromClientHello without the extension is null" {
    const hello = testHex("0100002d0303" ++ TEST_RANDOM ++ "00000213010100" ++ "0000");

    try std.testing.expect(fromClientHello(&hello) == null);
}

test "zix http3 quic: transport params, fromClientHello finds the extension" {
    const ext = "00390006" ++ "040480100000";
    const hello = testHex("010000370303" ++ TEST_RANDOM ++ "00000213010100" ++ "000a" ++ ext);
    const params = fromClientHello(&hello).?;

    try std.testing.expectEqual(@as(u64, 1048576), params.initial_max_data);
}

test "zix http3 quic: transport params, fromClientHello on another message is null" {
    try std.testing.expect(fromClientHello(&testHex("02000000")) == null);
}

test "zix http3 quic: transport params, fromClientHello on a cut hello is null" {
    const hello = testHex("010000370303" ++ TEST_RANDOM ++ "00000213010100" ++ "000a0039");

    try std.testing.expect(fromClientHello(&hello) == null);
}

