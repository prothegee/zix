//! ZIX Webrtc datachannel dcep message type
//!
//! ### file: src/zix/udp/webrtc/datachannel/dcep/message_type.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What a DCEP message is (RFC 8832 8.2.1).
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
const dcep = @import("../dcep.zig");

// --------------------------------------------------------- //
// Public:

/// What a DCEP message is (RFC 8832 8.2.1).
pub const MessageType = enum(u8) {
    /// The channel is up, sent by the side that did not open it.
    ACK = 0x02,
    /// Open a channel with these properties.
    OPEN = 0x03,
    _,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc datachannel: dcep messageType, the two type numbers match RFC 8832 8.2.1" {
    try std.testing.expectEqual(@as(u8, 0x02), @backingInt(MessageType.ACK));
    try std.testing.expectEqual(@as(u8, 0x03), @backingInt(MessageType.OPEN));
}

test "zix webrtc datachannel: dcep writeAck, the whole message is one byte" {
    var buf: [4]u8 = undefined;
    const ack = try dcep.writeAck(&buf);

    try std.testing.expectEqual(@as(usize, 1), ack.len);
    try std.testing.expectEqual(MessageType.ACK, try dcep.messageType(ack));
}

