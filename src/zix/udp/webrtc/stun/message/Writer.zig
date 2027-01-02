//! ZIX Webrtc stun message Writer
//!
//! ### file: src/zix/udp/webrtc/stun/message/Writer.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Builds a STUN message in place. The header length field is kept correct after every append,
//! so the buffer is a complete message at all times.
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
const Attribute = @import("Attribute.zig");
const AttributeType = @import("attribute_type.zig").AttributeType;
const Class = @import("class.zig").Class;
const FingerprintState = @import("fingerprint_state.zig").FingerprintState;
const IntegrityState = @import("integrity_state.zig").IntegrityState;
const Method = @import("method.zig").Method;
const message_mod = @import("../message.zig");

const IpAddress = std.Io.net.IpAddress;

// --------------------------------------------------------- //
// Fields:

buf: []u8,
len: usize,

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// Space for one attribute value, padding included. The TLV header is written by the caller,
/// which is why this hands back the value slice and not the whole attribute.
fn reserve(self: *Self, value_len: usize) Error![]u8 {
    if (value_len > std.math.maxInt(u16)) return Error.ZixWebrtc_StunMessageWriter_NoSpace;

    const attr_len = message_mod.ATTRIBUTE_HEADER_LEN + message_mod.padTo4(value_len);

    if (self.len + attr_len > self.buf.len) return Error.ZixWebrtc_StunMessageWriter_NoSpace;

    const value_start = self.len + message_mod.ATTRIBUTE_HEADER_LEN;
    @memset(self.buf[value_start .. self.len + attr_len], 0);

    return self.buf[value_start .. self.len + attr_len];
}

/// Account for an appended attribute and refresh the header length field.
fn commit(self: *Self, value_len: usize) void {
    self.len += message_mod.ATTRIBUTE_HEADER_LEN + message_mod.padTo4(value_len);

    std.mem.writeInt(u16, self.buf[2..4], @intCast(self.len - message_mod.HEADER_LEN), .big);
}

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// A buffer handed in is too small for what had to go in it.
    ZixWebrtc_StunMessageWriter_NoSpace,
};

/// Start a message with an empty attribute region.
///
/// Param:
/// buf - []u8 (destination, at least HEADER_LEN bytes)
/// class - Class
/// method - Method
/// transaction_id - [12]u8 (echoed from the request when answering)
///
/// Return:
/// - Writer
/// - Error.ZixWebrtc_StunMessageWriter_NoSpace when buf cannot hold the header
pub fn init(
    buf: []u8,
    class: Class,
    method: Method,
    transaction_id: [message_mod.TRANSACTION_ID_LEN]u8,
) Error!Self {
    if (buf.len < message_mod.HEADER_LEN) return Error.ZixWebrtc_StunMessageWriter_NoSpace;

    const class_bits: u16 = @backingInt(class);
    const method_bits: u16 = @backingInt(method);
    const message_type: u16 = (method_bits & 0x000F) |
        ((method_bits & 0x0070) << 1) |
        ((method_bits & 0x0F80) << 2) |
        ((class_bits & 0x1) << 4) |
        ((class_bits & 0x2) << 7);

    std.mem.writeInt(u16, buf[0..2], message_type, .big);
    std.mem.writeInt(u16, buf[2..4], 0, .big);
    std.mem.writeInt(u32, buf[4..8], message_mod.MAGIC_COOKIE, .big);
    @memcpy(buf[8..message_mod.HEADER_LEN], &transaction_id);

    return .{
        .buf = buf,
        .len = message_mod.HEADER_LEN,
    };
}

/// Append one TLV attribute, padding the value out to a 4-byte boundary.
pub fn addAttribute(self: *Self, kind: AttributeType, value: []const u8) Error!void {
    const dst = try self.reserve(value.len);
    @memcpy(dst[0..value.len], value);

    std.mem.writeInt(u16, self.buf[self.len..][0..2], @backingInt(kind), .big);
    std.mem.writeInt(u16, self.buf[self.len + 2 ..][0..2], @intCast(value.len), .big);

    self.commit(value.len);
}

/// Append XOR-MAPPED-ADDRESS for a peer (RFC 8489 14.2), obfuscated with this message's own
/// magic cookie and transaction id.
pub fn addXorMappedAddress(self: *Self, peer: IpAddress) Error!void {
    const value_len = message_mod.xorMappedAddressLen(peer);
    const dst = try self.reserve(value_len);
    const transaction_id: *const [message_mod.TRANSACTION_ID_LEN]u8 =
        self.buf[8..message_mod.HEADER_LEN];

    message_mod.encodeXorMappedAddress(dst[0..value_len], peer, transaction_id);
    std.mem.writeInt(
        u16,
        self.buf[self.len..][0..2],
        @backingInt(AttributeType.XOR_MAPPED_ADDRESS),
        .big,
    );
    std.mem.writeInt(u16, self.buf[self.len + 2 ..][0..2], @intCast(value_len), .big);

    self.commit(value_len);
}

/// Append ERROR-CODE (RFC 8489 14.8): 2 reserved bytes, the hundreds digit, the remainder,
/// then the reason phrase.
///
/// Param:
/// code - u16 (300 to 699)
/// reason - []const u8 (UTF-8 diagnostic text, not machine-read)
pub fn addErrorCode(self: *Self, code: u16, reason: []const u8) Error!void {
    const value_len = 4 + reason.len;
    const dst = try self.reserve(value_len);

    dst[0] = 0;
    dst[1] = 0;
    dst[2] = @intCast(code / 100);
    dst[3] = @intCast(code % 100);
    @memcpy(dst[4..value_len], reason);

    std.mem.writeInt(
        u16,
        self.buf[self.len..][0..2],
        @backingInt(AttributeType.ERROR_CODE),
        .big,
    );
    std.mem.writeInt(u16, self.buf[self.len + 2 ..][0..2], @intCast(value_len), .big);

    self.commit(value_len);
}

/// Append UNKNOWN-ATTRIBUTES (RFC 8489 14.9), the list a 420 response owes the sender.
pub fn addUnknownAttributes(self: *Self, kinds: []const AttributeType) Error!void {
    const value_len = kinds.len * 2;
    const dst = try self.reserve(value_len);

    for (kinds, 0..) |kind, i| std.mem.writeInt(
        u16,
        dst[i * 2 ..][0..2],
        @backingInt(kind),
        .big,
    );

    std.mem.writeInt(
        u16,
        self.buf[self.len..][0..2],
        @backingInt(AttributeType.UNKNOWN_ATTRIBUTES),
        .big,
    );
    std.mem.writeInt(u16, self.buf[self.len + 2 ..][0..2], @intCast(value_len), .big);

    self.commit(value_len);
}

/// Append MESSAGE-INTEGRITY (RFC 8489 14.5), an HMAC-SHA1 over everything written so far.
///
/// Note:
/// - Only FINGERPRINT may follow it. Any other attribute appended afterwards is one the peer
///   is required to ignore, so it would be carried at full cost and never read.
///
/// Param:
/// key - []const u8 (short-term credential: the password itself, RFC 8489 9.1.1)
pub fn addMessageIntegrity(self: *Self, key: []const u8) Error!void {
    _ = try self.reserve(message_mod.MESSAGE_INTEGRITY_VALUE_LEN);

    const attr_start = self.len;
    std.mem.writeInt(
        u16,
        self.buf[attr_start..][0..2],
        @backingInt(AttributeType.MESSAGE_INTEGRITY),
        .big,
    );
    std.mem.writeInt(
        u16,
        self.buf[attr_start + 2 ..][0..2],
        @intCast(message_mod.MESSAGE_INTEGRITY_VALUE_LEN),
        .big,
    );

    // The length field must count this attribute before the MAC is taken, so commit first.
    self.commit(message_mod.MESSAGE_INTEGRITY_VALUE_LEN);

    const mac = message_mod.integrityMac(self.buf[0..self.len], attr_start, key);
    @memcpy(
        self.buf[attr_start +
            message_mod.ATTRIBUTE_HEADER_LEN ..][0..message_mod.MESSAGE_INTEGRITY_VALUE_LEN],
        &mac,
    );
}

/// Append FINGERPRINT (RFC 8489 14.7). It must be the last attribute, since its CRC covers
/// every byte before it and the header length must already count the attribute itself.
pub fn addFingerprint(self: *Self) Error!void {
    _ = try self.reserve(4);

    const attr_start = self.len;
    std.mem.writeInt(
        u16,
        self.buf[attr_start..][0..2],
        @backingInt(AttributeType.FINGERPRINT),
        .big,
    );
    std.mem.writeInt(u16, self.buf[attr_start + 2 ..][0..2], 4, .big);

    // The length field must count this attribute before the CRC is taken, so commit first.
    self.commit(4);

    const crc = std.hash.Crc32.hash(self.buf[0..attr_start]) ^ message_mod.FINGERPRINT_XOR;
    std.mem.writeInt(
        u32,
        self.buf[attr_start + message_mod.ATTRIBUTE_HEADER_LEN ..][0..4],
        crc,
        .big,
    );
}

/// The finished message.
pub fn finish(self: *const Self) []const u8 {
    return self.buf[0..self.len];
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const TEST_TRANSACTION_ID: [message_mod.TRANSACTION_ID_LEN]u8 = .{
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

test "zix webrtc stun: message type, all four classes round trip" {
    const cases = [_]struct { class: Class, wire: u16 }{
        .{
            .class = .REQUEST,
            .wire = 0x0001,
        },
        .{
            .class = .INDICATION,
            .wire = 0x0011,
        },
        .{
            .class = .SUCCESS_RESPONSE,
            .wire = 0x0101,
        },
        .{
            .class = .ERROR_RESPONSE,
            .wire = 0x0111,
        },
    };

    for (cases) |case| {
        var buf: [32]u8 = undefined;
        var writer = try Self.init(&buf, case.class, .BINDING, TEST_TRANSACTION_ID);
        const datagram = writer.finish();

        try std.testing.expectEqual(case.wire, std.mem.readInt(u16, datagram[0..2], .big));

        const message = try message_mod.parse(datagram);
        try std.testing.expectEqual(case.class, message.class);
        try std.testing.expectEqual(Method.BINDING, message.method);
    }
}

test "zix webrtc stun: message method, an unknown method survives the round trip" {
    const allocate: Method = @fromBackingInt(@intCast(0x003));

    var buf: [32]u8 = undefined;
    var writer = try Self.init(&buf, .REQUEST, allocate, TEST_TRANSACTION_ID);

    const message = try message_mod.parse(writer.finish());
    try std.testing.expectEqual(allocate, message.method);
    try std.testing.expect(message.method != .BINDING);
}

test "zix webrtc stun: message parse, an attribute running past the end is rejected" {
    var buf: [64]u8 = undefined;
    var writer = try Self.init(&buf, .REQUEST, .BINDING, TEST_TRANSACTION_ID);
    try writer.addAttribute(.SOFTWARE, "zix");

    const datagram = writer.finish();
    var overrun: [message_mod.HEADER_LEN + 8]u8 = datagram[0 .. message_mod.HEADER_LEN + 8].*;

    // Value length 8 needs 12 bytes of attribute, only 8 are present.
    std.mem.writeInt(u16, overrun[message_mod.HEADER_LEN + 2 ..][0..2], 8, .big);
    try std.testing.expectError(
        error.ZixWebrtc_StunMessage_BadAttribute,
        message_mod.parse(&overrun),
    );
}

test "zix webrtc stun: message attributes, padding is written and skipped" {
    var buf: [128]u8 = undefined;
    var writer = try Self.init(&buf, .REQUEST, .BINDING, TEST_TRANSACTION_ID);
    try writer.addAttribute(.SOFTWARE, "zix");
    try writer.addAttribute(.USERNAME, "abcd");

    const datagram = writer.finish();

    // 3-byte value takes 4 bytes of padded room, 4-byte value takes 4.
    try std.testing.expectEqual(@as(usize, message_mod.HEADER_LEN + 8 + 8), datagram.len);
    try std.testing.expectEqual(@as(u8, 0), datagram[message_mod.HEADER_LEN + 4 + 3]);

    const message = try message_mod.parse(datagram);
    var iterator = message.attributes();

    const first = iterator.next().?;
    try std.testing.expectEqual(AttributeType.SOFTWARE, first.kind);
    try std.testing.expectEqualStrings("zix", first.value);
    try std.testing.expectEqual(@as(usize, message_mod.HEADER_LEN), first.offset);

    const second = iterator.next().?;
    try std.testing.expectEqual(AttributeType.USERNAME, second.kind);
    try std.testing.expectEqualStrings("abcd", second.value);

    try std.testing.expectEqual(@as(?Attribute, null), iterator.next());
}

test "zix webrtc stun: message find, returns the first occurrence and null when absent" {
    var buf: [128]u8 = undefined;
    var writer = try Self.init(&buf, .REQUEST, .BINDING, TEST_TRANSACTION_ID);
    try writer.addAttribute(.SOFTWARE, "first");
    try writer.addAttribute(.SOFTWARE, "second");

    const message = try message_mod.parse(writer.finish());
    try std.testing.expectEqualStrings("first", message.find(.SOFTWARE).?.value);
    try std.testing.expectEqual(@as(?Attribute, null), message.find(.USERNAME));
}

test "zix webrtc stun: xor-mapped-address, the writer reports the peer it was handed" {
    const peer: IpAddress = .{ .ip4 = .{
        .bytes = .{ 203, 0, 113, 9 },
        .port = 41000,
    } };

    var buf: [64]u8 = undefined;
    var writer = try Self.init(&buf, .SUCCESS_RESPONSE, .BINDING, TEST_TRANSACTION_ID);
    try writer.addXorMappedAddress(peer);

    const message = try message_mod.parse(writer.finish());
    const attr = message.find(.XOR_MAPPED_ADDRESS).?;
    const decoded = try message_mod.decodeXorMappedAddress(attr.value, &message.transaction_id);

    try std.testing.expectEqualSlices(u8, &peer.ip4.bytes, &decoded.ip4.bytes);
    try std.testing.expectEqual(peer.ip4.port, decoded.ip4.port);
}

test "zix webrtc stun: fingerprint, verifies clean and fails on a single flipped byte" {
    var buf: [128]u8 = undefined;
    var writer = try Self.init(&buf, .SUCCESS_RESPONSE, .BINDING, TEST_TRANSACTION_ID);
    try writer.addAttribute(.SOFTWARE, "zix");
    try writer.addFingerprint();

    const datagram = writer.finish();
    const message = try message_mod.parse(datagram);

    try std.testing.expectEqual(FingerprintState.VALID, message.fingerprint());

    // The header length counts the fingerprint, the CRC covers everything before it.
    const attr = message.find(.FINGERPRINT).?;
    try std.testing.expectEqual(datagram.len, attr.offset + message_mod.FINGERPRINT_LEN);
    try std.testing.expectEqual(
        std.hash.Crc32.hash(datagram[0..attr.offset]) ^ message_mod.FINGERPRINT_XOR,
        std.mem.readInt(u32, attr.value[0..4], .big),
    );

    var tampered: [128]u8 = undefined;
    @memcpy(tampered[0..datagram.len], datagram);
    tampered[message_mod.HEADER_LEN + 5] ^= 0x01;

    const bad = try message_mod.parse(tampered[0..datagram.len]);
    try std.testing.expectEqual(FingerprintState.INVALID, bad.fingerprint());
}

test "zix webrtc stun: writer, refuses to overflow the caller buffer" {
    var buf: [message_mod.HEADER_LEN + 7]u8 = undefined;
    var writer = try Self.init(&buf, .REQUEST, .BINDING, TEST_TRANSACTION_ID);

    // 4 bytes of TLV header plus a padded 4-byte value needs 8, only 7 are left.
    try std.testing.expectError(
        error.ZixWebrtc_StunMessageWriter_NoSpace,
        writer.addAttribute(.SOFTWARE, "zix"),
    );
    try std.testing.expectEqual(@as(usize, message_mod.HEADER_LEN), writer.finish().len);

    var too_small: [message_mod.HEADER_LEN - 1]u8 = undefined;
    try std.testing.expectError(
        error.ZixWebrtc_StunMessageWriter_NoSpace,
        Self.init(&too_small, .REQUEST, .BINDING, TEST_TRANSACTION_ID),
    );
}

test "zix webrtc stun: unknown attributes, the scan dedups and stops at the caller cap" {
    var request_buf: [256]u8 = undefined;
    var writer = try Self.init(&request_buf, .REQUEST, .BINDING, TEST_TRANSACTION_ID);
    try writer.addAttribute(.SOFTWARE, "known optional");
    try writer.addAttribute(.USERNAME, "known required");
    try writer.addAttribute(@fromBackingInt(@intCast(0x8042)), "unknown optional");
    try writer.addAttribute(@fromBackingInt(@intCast(0x0042)), "unknown required");
    try writer.addAttribute(@fromBackingInt(@intCast(0x0042)), "same one again");
    try writer.addAttribute(@fromBackingInt(@intCast(0x0043)), "another");

    const message = try message_mod.parse(writer.finish());

    var room_for_two: [2]AttributeType = undefined;
    const both = message_mod.collectUnknownRequired(message, &room_for_two);
    try std.testing.expectEqual(@as(usize, 2), both.len);
    try std.testing.expectEqual(@as(AttributeType, @fromBackingInt(@intCast(0x0042))), both[0]);
    try std.testing.expectEqual(@as(AttributeType, @fromBackingInt(@intCast(0x0043))), both[1]);

    var room_for_one: [1]AttributeType = undefined;
    try std.testing.expectEqual(
        @as(usize, 1),
        message_mod.collectUnknownRequired(message, &room_for_one).len,
    );
}

test "zix webrtc stun: unknown attributes, a message of understood types collects nothing" {
    var request_buf: [128]u8 = undefined;
    var writer = try Self.init(&request_buf, .REQUEST, .BINDING, TEST_TRANSACTION_ID);
    try writer.addAttribute(.USERNAME, "zix:peer");
    try writer.addAttribute(.PRIORITY, &[_]u8{ 0x6e, 0x00, 0x01, 0xff });
    try writer.addAttribute(.USE_CANDIDATE, "");
    try writer.addFingerprint();

    const message = try message_mod.parse(writer.finish());

    var room: [4]AttributeType = undefined;
    try std.testing.expectEqual(
        @as(usize, 0),
        message_mod.collectUnknownRequired(message, &room).len,
    );
}

test "zix webrtc stun: message-integrity, the mac survives a fingerprint appended after it" {
    const password: []const u8 = "VOkJxbRl1RmTxUk/WvJxBt";

    var buf: [128]u8 = undefined;
    var writer = try Self.init(&buf, .REQUEST, .BINDING, TEST_TRANSACTION_ID);
    try writer.addAttribute(.USERNAME, "zix:peer");
    try writer.addMessageIntegrity(password);

    // The length field counts the integrity attribute and stops there.
    const before_fingerprint = writer.finish();
    const attr = (try message_mod.parse(before_fingerprint)).find(.MESSAGE_INTEGRITY).?;
    try std.testing.expectEqual(
        before_fingerprint.len,
        attr.offset + message_mod.MESSAGE_INTEGRITY_LEN,
    );

    // Appending FINGERPRINT rewrites that length field, and the MAC must still verify.
    try writer.addFingerprint();

    const message = try message_mod.parse(writer.finish());
    try std.testing.expectEqual(IntegrityState.VALID, message.messageIntegrity(password));
    try std.testing.expectEqual(FingerprintState.VALID, message.fingerprint());
}

test "zix webrtc stun: message-integrity, absent reads as absent and a tampered body fails" {
    const password: []const u8 = "VOkJxbRl1RmTxUk/WvJxBt";

    var plain_buf: [64]u8 = undefined;
    var plain = try Self.init(&plain_buf, .REQUEST, .BINDING, TEST_TRANSACTION_ID);
    try plain.addAttribute(.USERNAME, "zix:peer");

    try std.testing.expectEqual(
        IntegrityState.ABSENT,
        (try message_mod.parse(plain.finish())).messageIntegrity(password),
    );

    var buf: [128]u8 = undefined;
    var writer = try Self.init(&buf, .REQUEST, .BINDING, TEST_TRANSACTION_ID);
    try writer.addAttribute(.USERNAME, "zix:peer");
    try writer.addMessageIntegrity(password);
    try writer.addFingerprint();

    const datagram = writer.finish();

    var tampered: [128]u8 = undefined;
    @memcpy(tampered[0..datagram.len], datagram);
    tampered[message_mod.HEADER_LEN + 4] ^= 0x01;

    // The username changed, so the MAC no longer matches even though nothing else moved.
    const bad = try message_mod.parse(tampered[0..datagram.len]);
    try std.testing.expectEqual(IntegrityState.INVALID, bad.messageIntegrity(password));
}

test "zix webrtc stun: message-integrity, a truncated value is rejected" {
    const password: []const u8 = "VOkJxbRl1RmTxUk/WvJxBt";

    var buf: [128]u8 = undefined;
    var writer = try Self.init(&buf, .REQUEST, .BINDING, TEST_TRANSACTION_ID);
    try writer.addAttribute(.MESSAGE_INTEGRITY, "short");

    try std.testing.expectEqual(
        IntegrityState.INVALID,
        (try message_mod.parse(writer.finish())).messageIntegrity(password),
    );
}

test "zix webrtc stun: message-integrity, the writer refuses to overflow the caller buffer" {
    var buf: [message_mod.HEADER_LEN + message_mod.MESSAGE_INTEGRITY_LEN - 1]u8 = undefined;
    var writer = try Self.init(&buf, .REQUEST, .BINDING, TEST_TRANSACTION_ID);

    try std.testing.expectError(
        error.ZixWebrtc_StunMessageWriter_NoSpace,
        writer.addMessageIntegrity("password"),
    );
    try std.testing.expectEqual(@as(usize, message_mod.HEADER_LEN), writer.finish().len);
}

