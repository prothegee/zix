//! ZIX Webrtc stun message
//!
//! ### file: src/zix/udp/webrtc/stun/message.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! STUN message codec (RFC 8489 5 / 14).
//!
//! ### note:
//!
//! - This file is the container only. Which class may arrive, and what a server answers with, is
//!   the transaction's concern (see binding.zig, and ice/lite.zig for connectivity checks).
//! - Padding is required, including on the last attribute, because the header length counts it.
//!   A message whose final attribute drops its padding is rejected as malformed.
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

const HmacSha1 = std.crypto.auth.hmac.HmacSha1;
const IpAddress = std.Io.net.IpAddress;

// --------------------------------------------------------- //
// Private:

/// First attribute type of the comprehension-optional range (RFC 8489 14).
const COMPREHENSION_OPTIONAL_MIN: u16 = 0x8000;

/// Address family byte inside a MAPPED-ADDRESS or XOR-MAPPED-ADDRESS value (RFC 8489 14.1).
const FAMILY_IP4: u8 = 0x01;

const FAMILY_IP6: u8 = 0x02;

/// Whether a type is already collected, so a repeated attribute is named once.
fn listed(kinds: []const AttributeType, kind: AttributeType) bool {
    for (kinds) |seen| {
        if (seen == kind) return true;
    }

    return false;
}

// --------------------------------------------------------- //
// Public:

/// What `parse` can raise.
pub const ParseError = error{
    /// An attribute that runs past the message, or does not hold what its type needs.
    ZixWebrtc_StunMessage_BadAttribute,
    /// A cause length below the cause header size.
    ZixWebrtc_StunMessage_BadLength,
    /// The magic cookie or the two leading zero bits are wrong.
    ZixWebrtc_StunMessage_NotStun,
    /// A body shorter than the chunk type requires.
    ZixWebrtc_StunMessage_Truncated,
};

pub const Error = error{
    /// An attribute that runs past the message, or does not hold what its type needs.
    ZixWebrtc_StunMessage_BadAttribute,
};

/// Fixed value in every STUN header (RFC 8489 5), and the XOR mask for the mapped address.
pub const MAGIC_COOKIE: u32 = 0x2112A442;

/// Size of the STUN header. The header length field counts everything after these bytes.
pub const HEADER_LEN: usize = 20;

/// Size of the transaction id, 96 bits (RFC 8489 5).
pub const TRANSACTION_ID_LEN: usize = 12;

/// Size of a TLV attribute header: 16-bit type plus 16-bit length (RFC 8489 14).
pub const ATTRIBUTE_HEADER_LEN: usize = 4;

/// Size of a FINGERPRINT attribute on the wire: the TLV header plus a 4-byte CRC.
pub const FINGERPRINT_LEN: usize = ATTRIBUTE_HEADER_LEN + 4;

/// Size of a MESSAGE-INTEGRITY value, one HMAC-SHA1 output (RFC 8489 14.5).
pub const MESSAGE_INTEGRITY_VALUE_LEN: usize = HmacSha1.mac_length;

/// Size of a MESSAGE-INTEGRITY attribute on the wire: the TLV header plus the HMAC.
pub const MESSAGE_INTEGRITY_LEN: usize = ATTRIBUTE_HEADER_LEN + MESSAGE_INTEGRITY_VALUE_LEN;

/// XOR mask applied to the CRC-32 that FINGERPRINT carries (RFC 8489 14.7). It keeps a plain
/// CRC-32 from another protocol reading as a valid STUN fingerprint.
pub const FINGERPRINT_XOR: u32 = 0x5354554E;

/// One attribute of a parsed message.
pub const Attribute = @import("message/Attribute.zig");

/// A validated STUN message. Borrows the datagram, it copies nothing.
pub const Message = @import("message/Message.zig");

/// Walks the attribute region of an already validated message, so `next` cannot fail.
pub const AttributeIterator = @import("message/AttributeIterator.zig");

/// Builds a STUN message in place. The header length field is kept correct after every append,
/// so the buffer is a complete message at all times.
pub const Writer = @import("message/Writer.zig");

/// Message class, the 2 bits interleaved into the message type field (RFC 8489 5).
pub const Class = @import("message/class.zig").Class;

/// Message method. RFC 8489 defines Binding alone, any other value decodes as an unnamed tag so
/// an extension method (TURN Allocate, for one) round-trips without being understood.
pub const Method = @import("message/method.zig").Method;

/// Attribute type registry (RFC 8489 18.3, plus the ICE types RFC 8445 16.1 registers). A type
/// below 0x8000 is comprehension-required: a receiver that does not understand it cannot process
/// the message and must answer 420.
pub const AttributeType = @import("message/attribute_type.zig").AttributeType;

/// Whether a FINGERPRINT attribute was present, and if so whether its CRC matched.
pub const FingerprintState = @import("message/fingerprint_state.zig").FingerprintState;

/// Whether a MESSAGE-INTEGRITY attribute was present, and if so whether its HMAC matched the
/// key.
pub const IntegrityState = @import("message/integrity_state.zig").IntegrityState;

/// Decode and validate a datagram as a STUN message (RFC 8489 5 / 6.3).
///
/// Note:
/// - The datagram must hold exactly one message. Trailing bytes are BadLength rather than being
///   ignored, because a UDP datagram carries one message and silence about junk hides bugs.
/// - Every attribute is bounds-checked here, which is what lets `attributes` be infallible.
///
/// Param:
/// datagram - []const u8 (one received datagram)
///
/// Return:
/// - Message (borrowing datagram)
/// - ParseError
pub fn parse(datagram: []const u8) ParseError!Message {
    if (datagram.len < HEADER_LEN) return ParseError.ZixWebrtc_StunMessage_Truncated;
    if (datagram[0] & 0xC0 != 0) return ParseError.ZixWebrtc_StunMessage_NotStun;
    if (std.mem.readInt(
        u32,
        datagram[4..8],
        .big,
    ) != MAGIC_COOKIE) return ParseError.ZixWebrtc_StunMessage_NotStun;

    const message_type = std.mem.readInt(u16, datagram[0..2], .big);
    const body_len = std.mem.readInt(u16, datagram[2..4], .big);

    if (body_len % 4 != 0) return ParseError.ZixWebrtc_StunMessage_BadLength;
    if (HEADER_LEN + body_len > datagram.len) return ParseError.ZixWebrtc_StunMessage_Truncated;
    if (HEADER_LEN + body_len < datagram.len) return ParseError.ZixWebrtc_StunMessage_BadLength;

    var pos: usize = HEADER_LEN;
    while (pos < datagram.len) {
        if (pos + ATTRIBUTE_HEADER_LEN > datagram.len) {
            return ParseError.ZixWebrtc_StunMessage_BadAttribute;
        }

        const value_len = std.mem.readInt(u16, datagram[pos + 2 ..][0..2], .big);
        const attr_len = ATTRIBUTE_HEADER_LEN + padTo4(value_len);

        if (pos + attr_len > datagram.len) return ParseError.ZixWebrtc_StunMessage_BadAttribute;

        pos += attr_len;
    }

    return .{
        .class = @fromBackingInt(
            @intCast(((message_type >> 4) & 0x1) | ((message_type >> 7) & 0x2)),
        ),
        .method = @fromBackingInt(@intCast(
            (message_type & 0x000F) | ((message_type >> 1) & 0x0070) |
                ((message_type >> 2) & 0x0F80),
        )),
        .transaction_id = datagram[8..HEADER_LEN].*,
        .bytes = datagram,
    };
}

/// Bytes an XOR-MAPPED-ADDRESS value occupies: 4 fixed bytes plus the address itself.
pub fn xorMappedAddressLen(peer: IpAddress) usize {
    return switch (peer) {
        .ip4 => 8,
        .ip6 => 20,
    };
}

/// Encode an XOR-MAPPED-ADDRESS value (RFC 8489 14.2).
///
/// Note:
/// - The port is masked with the top 16 bits of the magic cookie. An IPv4 address is masked with
///   the whole cookie, an IPv6 address with the cookie followed by the transaction id.
///
/// Param:
/// out - []u8 (exactly xorMappedAddressLen(peer) bytes)
/// peer - IpAddress (the reflexive address being reported)
/// transaction_id - *const [12]u8 (this message's transaction id, part of the IPv6 mask)
pub fn encodeXorMappedAddress(
    out: []u8,
    peer: IpAddress,
    transaction_id: *const [TRANSACTION_ID_LEN]u8,
) void {
    var mask: [16]u8 = undefined;
    std.mem.writeInt(u32, mask[0..4], MAGIC_COOKIE, .big);
    @memcpy(mask[4..16], transaction_id);

    out[0] = 0;

    switch (peer) {
        .ip4 => |addr| {
            out[1] = FAMILY_IP4;
            std.mem.writeInt(u16, out[2..4], addr.port, .big);
            @memcpy(out[4..8], &addr.bytes);
        },
        .ip6 => |addr| {
            out[1] = FAMILY_IP6;
            std.mem.writeInt(u16, out[2..4], addr.port, .big);
            @memcpy(out[4..20], &addr.bytes);
        },
    }

    out[2] ^= mask[0];
    out[3] ^= mask[1];
    for (out[4..], 0..) |*byte, i| byte.* ^= mask[i];
}

/// Decode an XOR-MAPPED-ADDRESS value (RFC 8489 14.2).
///
/// Param:
/// value - []const u8 (the attribute value, padding excluded)
/// transaction_id - *const [12]u8 (from the message carrying the attribute)
///
/// Return:
/// - IpAddress
/// - Error.ZixWebrtc_StunMessage_BadAttribute when the length does not match the family, or the
///   family is unknown
pub fn decodeXorMappedAddress(
    value: []const u8,
    transaction_id: *const [TRANSACTION_ID_LEN]u8,
) Error!IpAddress {
    if (value.len < 4) return Error.ZixWebrtc_StunMessage_BadAttribute;

    var mask: [16]u8 = undefined;
    std.mem.writeInt(u32, mask[0..4], MAGIC_COOKIE, .big);
    @memcpy(mask[4..16], transaction_id);

    const port = std.mem.readInt(u16, value[2..4], .big) ^ @as(u16, MAGIC_COOKIE >> 16);

    switch (value[1]) {
        FAMILY_IP4 => {
            if (value.len != 8) return Error.ZixWebrtc_StunMessage_BadAttribute;

            var bytes: [4]u8 = value[4..8].*;
            for (&bytes, 0..) |*byte, i| byte.* ^= mask[i];

            return .{ .ip4 = .{
                .bytes = bytes,
                .port = port,
            } };
        },
        FAMILY_IP6 => {
            if (value.len != 20) return Error.ZixWebrtc_StunMessage_BadAttribute;

            var bytes: [16]u8 = value[4..20].*;
            for (&bytes, 0..) |*byte, i| byte.* ^= mask[i];

            return .{ .ip6 = .{
                .bytes = bytes,
                .port = port,
            } };
        },
        else => return Error.ZixWebrtc_StunMessage_BadAttribute,
    }
}

/// Whether a receiver that does not understand this type must reject the message (RFC 8489 14).
pub fn isComprehensionRequired(kind: AttributeType) bool {
    return @backingInt(kind) < COMPREHENSION_OPTIONAL_MIN;
}

/// Whether this codec knows the attribute type, which is what an unknown-attribute scan asks.
pub fn isKnown(kind: AttributeType) bool {
    return switch (kind) {
        .MAPPED_ADDRESS,
        .USERNAME,
        .MESSAGE_INTEGRITY,
        .ERROR_CODE,
        .UNKNOWN_ATTRIBUTES,
        .REALM,
        .NONCE,
        .MESSAGE_INTEGRITY_SHA256,
        .PASSWORD_ALGORITHM,
        .USERHASH,
        .XOR_MAPPED_ADDRESS,
        .PRIORITY,
        .USE_CANDIDATE,
        .PASSWORD_ALGORITHMS,
        .ALTERNATE_DOMAIN,
        .SOFTWARE,
        .ALTERNATE_SERVER,
        .FINGERPRINT,
        .ICE_CONTROLLED,
        .ICE_CONTROLLING,
        => true,
        _ => false,
    };
}

/// Collect the comprehension-required attribute types this codec does not know, which is exactly
/// the list a 420 error response owes the sender (RFC 8489 6.3.1).
///
/// Note:
/// - A repeated type is listed once, and collection stops when out is full. The list is
///   diagnostic, never machine-read, so truncating it costs the sender nothing.
///
/// Param:
/// msg - Message (an already parsed request)
/// out - []AttributeType (caller storage, its length is the cap)
///
/// Return:
/// - []AttributeType (a prefix of out, empty when every attribute is understood)
pub fn collectUnknownRequired(msg: Message, out: []AttributeType) []AttributeType {
    var count: usize = 0;

    var iterator = msg.attributes();
    while (iterator.next()) |attr| {
        if (count == out.len) break;
        if (!isComprehensionRequired(attr.kind)) continue;
        if (isKnown(attr.kind)) continue;
        if (listed(out[0..count], attr.kind)) continue;

        out[count] = attr.kind;
        count += 1;
    }

    return out[0..count];
}

/// HMAC-SHA1 over the message prefix a MESSAGE-INTEGRITY attribute covers (RFC 8489 14.5).
///
/// Note:
/// - The header is copied so the length field can be rewritten to end at the attribute without
///   touching the caller's bytes. Everything after the header is hashed in place.
pub fn integrityMac(
    bytes: []const u8,
    attr_offset: usize,
    key: []const u8,
) [MESSAGE_INTEGRITY_VALUE_LEN]u8 {
    var header: [HEADER_LEN]u8 = bytes[0..HEADER_LEN].*;
    std.mem.writeInt(
        u16,
        header[2..4],
        @intCast(attr_offset + MESSAGE_INTEGRITY_LEN - HEADER_LEN),
        .big,
    );

    var mac = HmacSha1.init(key);
    mac.update(&header);
    mac.update(bytes[HEADER_LEN..attr_offset]);

    var out: [MESSAGE_INTEGRITY_VALUE_LEN]u8 = undefined;
    mac.final(&out);

    return out;
}

/// Round a value length up to the 4-byte boundary every attribute ends on (RFC 8489 14).
pub fn padTo4(value_len: usize) usize {
    return (value_len + 3) & ~@as(usize, 3);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const TEST_TRANSACTION_ID: [TRANSACTION_ID_LEN]u8 = .{
    0xB7,
    0xE7,
    0xA7,
    0x01,
    0xBC,
    0x34,
    0xD6,
    0x86,
    0xFA,
    0x87,
    0xDF,
    0xAE,
};

/// A binding request with no attributes, the smallest legal STUN message.
fn testBindingRequest(buf: []u8) []const u8 {
    var writer = Writer.init(buf, .REQUEST, .BINDING, TEST_TRANSACTION_ID) catch unreachable;

    return writer.finish();
}

test "zix webrtc stun: message parse, non-stun bytes are rejected before anything else" {
    var buf: [64]u8 = undefined;
    const datagram = testBindingRequest(&buf);

    try std.testing.expectError(
        error.ZixWebrtc_StunMessage_Truncated,
        parse(datagram[0 .. HEADER_LEN - 1]),
    );
    try std.testing.expectError(error.ZixWebrtc_StunMessage_Truncated, parse(&[_]u8{}));

    // A DTLS handshake record shares the port and must not read as STUN (RFC 7983).
    var dtls_record: [23]u8 = @splat(0);
    dtls_record[0] = 0x16;
    dtls_record[1] = 0xfe;
    dtls_record[2] = 0xfd;
    try std.testing.expectError(error.ZixWebrtc_StunMessage_NotStun, parse(&dtls_record));

    var wrong_cookie: [HEADER_LEN]u8 = datagram[0..HEADER_LEN].*;
    wrong_cookie[4] = 0x00;
    try std.testing.expectError(error.ZixWebrtc_StunMessage_NotStun, parse(&wrong_cookie));

    var high_bits: [HEADER_LEN]u8 = datagram[0..HEADER_LEN].*;
    high_bits[0] = 0x40;
    try std.testing.expectError(error.ZixWebrtc_StunMessage_NotStun, parse(&high_bits));
}

test "zix webrtc stun: message parse, length field must agree with the datagram" {
    var buf: [64]u8 = undefined;
    const datagram = testBindingRequest(&buf);

    var not_multiple: [HEADER_LEN]u8 = datagram[0..HEADER_LEN].*;
    std.mem.writeInt(u16, not_multiple[2..4], 3, .big);
    try std.testing.expectError(error.ZixWebrtc_StunMessage_BadLength, parse(&not_multiple));

    var claims_more: [HEADER_LEN]u8 = datagram[0..HEADER_LEN].*;
    std.mem.writeInt(u16, claims_more[2..4], 8, .big);
    try std.testing.expectError(error.ZixWebrtc_StunMessage_Truncated, parse(&claims_more));

    var trailing: [HEADER_LEN + 4]u8 = undefined;
    @memcpy(trailing[0..HEADER_LEN], datagram[0..HEADER_LEN]);
    @memset(trailing[HEADER_LEN..], 0);
    try std.testing.expectError(error.ZixWebrtc_StunMessage_BadLength, parse(&trailing));
}

test "zix webrtc stun: xor-mapped-address, RFC 5769 ipv4 sample encodes byte for byte" {
    // 192.0.2.1:32853 masked with the magic cookie gives port 0xA147 and address E1 12 A6 43.
    const peer: IpAddress = .{ .ip4 = .{
        .bytes = .{ 192, 0, 2, 1 },
        .port = 32853,
    } };

    var value: [8]u8 = undefined;
    encodeXorMappedAddress(&value, peer, &TEST_TRANSACTION_ID);

    try std.testing.expectEqualSlices(
        u8,
        &[_]u8{ 0x00, 0x01, 0xA1, 0x47, 0xE1, 0x12, 0xA6, 0x43 },
        &value,
    );

    const decoded = try decodeXorMappedAddress(&value, &TEST_TRANSACTION_ID);
    try std.testing.expectEqualSlices(u8, &peer.ip4.bytes, &decoded.ip4.bytes);
    try std.testing.expectEqual(@as(u16, 32853), decoded.ip4.port);
}

test "zix webrtc stun: xor-mapped-address, ipv6 masks with the transaction id" {
    const peer: IpAddress = .{ .ip6 = .{
        .bytes = .{
            0x20,
            0x01,
            0x0d,
            0xb8,
            0x12,
            0x34,
            0x56,
            0x78,
            0x00,
            0x11,
            0x22,
            0x33,
            0x44,
            0x55,
            0x66,
            0x77,
        },
        .port = 32853,
    } };

    var value: [20]u8 = undefined;
    encodeXorMappedAddress(&value, peer, &TEST_TRANSACTION_ID);

    try std.testing.expectEqual(FAMILY_IP6, value[1]);
    try std.testing.expectEqual(@as(u8, 0x20 ^ 0x21), value[4]);
    try std.testing.expectEqual(@as(u8, 0x77 ^ TEST_TRANSACTION_ID[11]), value[19]);

    const decoded = try decodeXorMappedAddress(&value, &TEST_TRANSACTION_ID);
    try std.testing.expectEqualSlices(u8, &peer.ip6.bytes, &decoded.ip6.bytes);
    try std.testing.expectEqual(@as(u16, 32853), decoded.ip6.port);

    // The same bytes under a different transaction id must not decode back to the same address.
    var other_id: [TRANSACTION_ID_LEN]u8 = TEST_TRANSACTION_ID;
    other_id[0] +%= 1;

    const wrong = try decodeXorMappedAddress(&value, &other_id);
    try std.testing.expect(!std.mem.eql(u8, &peer.ip6.bytes, &wrong.ip6.bytes));
}

test "zix webrtc stun: xor-mapped-address, a bad family or length is rejected" {
    var value: [8]u8 = .{ 0x00, 0x09, 0xA1, 0x47, 0xE1, 0x12, 0xA6, 0x43 };
    try std.testing.expectError(
        error.ZixWebrtc_StunMessage_BadAttribute,
        decodeXorMappedAddress(&value, &TEST_TRANSACTION_ID),
    );

    value[1] = FAMILY_IP4;
    try std.testing.expectError(
        error.ZixWebrtc_StunMessage_BadAttribute,
        decodeXorMappedAddress(value[0..7], &TEST_TRANSACTION_ID),
    );
    try std.testing.expectError(
        error.ZixWebrtc_StunMessage_BadAttribute,
        decodeXorMappedAddress(value[0..3], &TEST_TRANSACTION_ID),
    );

    value[1] = FAMILY_IP6;
    try std.testing.expectError(
        error.ZixWebrtc_StunMessage_BadAttribute,
        decodeXorMappedAddress(&value, &TEST_TRANSACTION_ID),
    );
}

test "zix webrtc stun: attribute ranges, comprehension-required and known differ" {
    try std.testing.expect(isComprehensionRequired(.XOR_MAPPED_ADDRESS));
    try std.testing.expect(isComprehensionRequired(@fromBackingInt(@intCast(0x7FFF))));
    try std.testing.expect(!isComprehensionRequired(.FINGERPRINT));
    try std.testing.expect(!isComprehensionRequired(@fromBackingInt(@intCast(0x8000))));

    try std.testing.expect(isKnown(.XOR_MAPPED_ADDRESS));
    try std.testing.expect(isKnown(.FINGERPRINT));
    try std.testing.expect(!isKnown(@fromBackingInt(@intCast(0x0002))));
    try std.testing.expect(!isKnown(@fromBackingInt(@intCast(0x8888))));

    // The ICE attributes are comprehension-required in the request, so a receiver that did not
    // know them would answer 420 to every connectivity check.
    try std.testing.expect(isComprehensionRequired(.PRIORITY));
    try std.testing.expect(isComprehensionRequired(.USE_CANDIDATE));
    try std.testing.expect(isKnown(.PRIORITY));
    try std.testing.expect(isKnown(.USE_CANDIDATE));
    try std.testing.expect(isKnown(.ICE_CONTROLLED));
    try std.testing.expect(isKnown(.ICE_CONTROLLING));
}

