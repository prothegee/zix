//! ZIX Webrtc stun message class
//!
//! ### file: src/zix/udp/webrtc/stun/message/class.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Message class, the 2 bits interleaved into the message type field (RFC 8489 5).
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
const FingerprintState = @import("fingerprint_state.zig").FingerprintState;
const IntegrityState = @import("integrity_state.zig").IntegrityState;
const Method = @import("method.zig").Method;
const Writer = @import("Writer.zig");
const message_mod = @import("../message.zig");

// --------------------------------------------------------- //
// Public:

/// Message class, the 2 bits interleaved into the message type field (RFC 8489 5).
pub const Class = enum(u2) {
    REQUEST = 0b00,
    INDICATION = 0b01,
    SUCCESS_RESPONSE = 0b10,
    ERROR_RESPONSE = 0b11,
};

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

/// A binding request with no attributes, the smallest legal STUN message.
fn testBindingRequest(buf: []u8) []const u8 {
    var writer = Writer.init(buf, .REQUEST, .BINDING, TEST_TRANSACTION_ID) catch unreachable;

    return writer.finish();
}

test "zix webrtc stun: message parse, binding request header decodes" {
    var buf: [64]u8 = undefined;
    const datagram = testBindingRequest(&buf);

    try std.testing.expectEqual(@as(usize, message_mod.HEADER_LEN), datagram.len);
    try std.testing.expectEqual(@as(u16, 0x0001), std.mem.readInt(u16, datagram[0..2], .big));

    const message = try message_mod.parse(datagram);
    try std.testing.expectEqual(Class.REQUEST, message.class);
    try std.testing.expectEqual(Method.BINDING, message.method);
    try std.testing.expectEqualSlices(u8, &TEST_TRANSACTION_ID, &message.transaction_id);
    try std.testing.expectEqual(FingerprintState.ABSENT, message.fingerprint());
}

test "zix webrtc stun: message-integrity, RFC 5769 sample request verifies byte for byte" {
    // RFC 5769 2.1, the short-term credential sample: username evtj:h6vY, software "STUN test
    // client", carrying PRIORITY and ICE-CONTROLLED as a real connectivity check does.
    const sample = [_]u8{
        0x00, 0x01, 0x00, 0x58,
        0x21, 0x12, 0xa4, 0x42,
        0xb7, 0xe7, 0xa7, 0x01,
        0xbc, 0x34, 0xd6, 0x86,
        0xfa, 0x87, 0xdf, 0xae,
        0x80, 0x22, 0x00, 0x10,
        0x53, 0x54, 0x55, 0x4e,
        0x20, 0x74, 0x65, 0x73,
        0x74, 0x20, 0x63, 0x6c,
        0x69, 0x65, 0x6e, 0x74,
        0x00, 0x24, 0x00, 0x04,
        0x6e, 0x00, 0x01, 0xff,
        0x80, 0x29, 0x00, 0x08,
        0x93, 0x2f, 0xf9, 0xb1,
        0x51, 0x26, 0x3b, 0x36,
        0x00, 0x06, 0x00, 0x09,
        0x65, 0x76, 0x74, 0x6a,
        0x3a, 0x68, 0x36, 0x76,
        0x59, 0x20, 0x20, 0x20,
        0x00, 0x08, 0x00, 0x14,
        0x9a, 0xea, 0xa7, 0x0c,
        0xbf, 0xd8, 0xcb, 0x56,
        0x78, 0x1e, 0xf2, 0xb5,
        0xb2, 0xd3, 0xf2, 0x49,
        0xc1, 0xb5, 0x71, 0xa2,
        0x80, 0x28, 0x00, 0x04,
        0xe5, 0x7a, 0x3b, 0xcf,
    };
    const password: []const u8 = "VOkJxbRl1RmTxUk/WvJxBt";

    const message = try message_mod.parse(&sample);
    try std.testing.expectEqual(Class.REQUEST, message.class);
    try std.testing.expectEqualStrings("evtj:h6vY", message.find(.USERNAME).?.value);

    // FINGERPRINT covers everything before it, so a clean CRC proves the bytes above are intact
    // before the MAC is judged.
    try std.testing.expectEqual(FingerprintState.VALID, message.fingerprint());
    try std.testing.expectEqual(IntegrityState.VALID, message.messageIntegrity(password));
    try std.testing.expectEqual(
        IntegrityState.INVALID,
        message.messageIntegrity("wrong password"),
    );
}

