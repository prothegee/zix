//! ZIX Webrtc stun message Message
//!
//! ### file: src/zix/udp/webrtc/stun/message/Message.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A validated STUN message. Borrows the datagram, it copies nothing.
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
const AttributeIterator = @import("AttributeIterator.zig");
const AttributeType = @import("attribute_type.zig").AttributeType;
const Class = @import("class.zig").Class;
const FingerprintState = @import("fingerprint_state.zig").FingerprintState;
const IntegrityState = @import("integrity_state.zig").IntegrityState;
const Method = @import("method.zig").Method;
const message = @import("../message.zig");

// --------------------------------------------------------- //
// Fields:

class: Class,
method: Method,
transaction_id: [message.TRANSACTION_ID_LEN]u8,
/// The whole message, header included. FINGERPRINT covers a prefix of this.
bytes: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Walk the attributes in wire order.
pub fn attributes(self: Self) AttributeIterator {
    return .{
        .bytes = self.bytes,
        .pos = message.HEADER_LEN,
    };
}

/// First attribute of a type, or null. RFC 8489 14 says only the first occurrence needs
/// processing, so a duplicate is skipped rather than being an error.
pub fn find(self: Self, kind: AttributeType) ?Attribute {
    var iterator = self.attributes();
    while (iterator.next()) |attr| {
        if (attr.kind == kind) return attr;
    }

    return null;
}

/// Check the FINGERPRINT attribute (RFC 8489 14.7).
///
/// Note:
/// - The CRC covers the message up to but excluding the attribute itself, while the header
///   length field already counts it.
/// - ABSENT is not a failure. FINGERPRINT is optional in plain STUN, so the caller decides
///   whether its usage requires one.
///
/// Return:
/// - FingerprintState
pub fn fingerprint(self: Self) FingerprintState {
    const attr = self.find(.FINGERPRINT) orelse return .ABSENT;

    if (attr.value.len != 4) return .INVALID;

    const carried = std.mem.readInt(u32, attr.value[0..4], .big);
    const expected = std.hash.Crc32.hash(self.bytes[0..attr.offset]) ^ message.FINGERPRINT_XOR;

    return if (carried == expected) .VALID else .INVALID;
}

/// Check the MESSAGE-INTEGRITY attribute against a key (RFC 8489 14.5).
///
/// Note:
/// - The HMAC covers the message up to but excluding the attribute, with the header length
///   field rewritten to end at it. That rewrite is what lets FINGERPRINT be appended
///   afterwards without invalidating the MAC.
/// - RFC 8489 14.5 says to ignore every attribute after MESSAGE-INTEGRITY except FINGERPRINT.
///   `find` returns the first occurrence of a type, so credentials read through it already
///   come from before the attribute and a second copy appended after it changes nothing.
/// - ABSENT is not a failure. Whether credentials are required is the transaction's rule, not
///   the container's.
///
/// Param:
/// key - []const u8 (short-term credential: the password itself, RFC 8489 9.1.1)
///
/// Return:
/// - IntegrityState
pub fn messageIntegrity(self: Self, key: []const u8) IntegrityState {
    const attr = self.find(.MESSAGE_INTEGRITY) orelse return .ABSENT;

    if (attr.value.len != message.MESSAGE_INTEGRITY_VALUE_LEN) return .INVALID;

    const expected = message.integrityMac(self.bytes, attr.offset, key);
    const carried: [message.MESSAGE_INTEGRITY_VALUE_LEN]u8 =
        attr.value[0..message.MESSAGE_INTEGRITY_VALUE_LEN].*;

    // Constant time: a MAC check that leaks how many bytes matched can be forged byte by byte.
    return if (std.crypto.timing_safe.eql(
        [message.MESSAGE_INTEGRITY_VALUE_LEN]u8,
        expected,
        carried,
    )) .VALID else .INVALID;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const TEST_KEY = "zixlocalpasswordaaaaaa";

/// A signed binding request with a fingerprint.
fn testBytes(buf: []u8) ![]const u8 {
    var writer = try message.Writer.init(buf, .REQUEST, .BINDING, @splat(1));
    try writer.addAttribute(.USERNAME, "zixL:peer");
    try writer.addMessageIntegrity(TEST_KEY);
    try writer.addFingerprint();

    return writer.finish();
}

test "zix webrtc stun: stun Message, a signed message verifies" {
    var buf: [256]u8 = undefined;
    const parsed: Self = try message.parse(try testBytes(&buf));

    try std.testing.expectEqual(IntegrityState.VALID, parsed.messageIntegrity(TEST_KEY));
    try std.testing.expectEqual(FingerprintState.VALID, parsed.fingerprint());
    try std.testing.expectEqualStrings("zixL:peer", parsed.find(.USERNAME).?.value);
}

test "zix webrtc stun: stun Message, one changed byte fails both checks" {
    var buf: [256]u8 = undefined;
    const written = try testBytes(&buf);
    buf[message.HEADER_LEN + message.ATTRIBUTE_HEADER_LEN] ^= 1;
    const parsed: Self = try message.parse(written);

    try std.testing.expectEqual(IntegrityState.INVALID, parsed.messageIntegrity(TEST_KEY));
    try std.testing.expectEqual(FingerprintState.INVALID, parsed.fingerprint());
}

test "zix webrtc stun: stun Message, a bare message has neither check" {
    var buf: [64]u8 = undefined;
    var writer = try message.Writer.init(&buf, .REQUEST, .BINDING, @splat(1));
    const parsed: Self = try message.parse(writer.finish());

    try std.testing.expectEqual(IntegrityState.ABSENT, parsed.messageIntegrity(TEST_KEY));
    try std.testing.expectEqual(FingerprintState.ABSENT, parsed.fingerprint());
}

