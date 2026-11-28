//! ZIX Udp feedback
//!
//! ### file: src/zix/udp/feedback.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What a typed UDP server sends back to a client: an ACK byte, a NACK byte,
//! or a full packet.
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
// Public:

/// Wire byte of an ACK: the server accepted the packet.
pub const ACK_BYTE: u8 = 0x06;

/// Wire byte of a NACK: the datagram had the wrong size.
pub const NACK_BYTE: u8 = 0x15;

/// Feedback a client receives from a typed server.
///
/// Param:
/// Packet - comptime type (the extern struct the server and client share)
///
/// Return:
/// - type (a tagged union: ack, nack, or packet)
pub fn FeedbackResult(comptime Packet: type) type {
    return union(enum) {
        /// The server accepted the packet (ACK_BYTE).
        ack,
        /// The server rejected the datagram, wrong size (NACK_BYTE).
        nack,
        /// The server sent a full packet back, an echo or a broadcast relay.
        packet: Packet,
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const TestPacket = extern struct {
    id: [4]u8,
    value: u32,
};

test "zix udp: feedback, ACK_BYTE is 0x06" {
    try std.testing.expectEqual(@as(u8, 0x06), ACK_BYTE);
}

test "zix udp: feedback, NACK_BYTE is 0x15" {
    try std.testing.expectEqual(@as(u8, 0x15), NACK_BYTE);
}

test "zix udp: FeedbackResult, ack is reachable" {
    const result: FeedbackResult(TestPacket) = .ack;

    try std.testing.expect(std.meta.activeTag(result) == .ack);
}

test "zix udp: FeedbackResult, nack is reachable" {
    const result: FeedbackResult(TestPacket) = .nack;

    try std.testing.expect(std.meta.activeTag(result) == .nack);
}

test "zix udp: FeedbackResult, packet keeps the payload" {
    const result: FeedbackResult(TestPacket) = .{
        .packet = .{
            .id = "abcd".*,
            .value = 7,
        },
    };

    try std.testing.expectEqualStrings("abcd", &result.packet.id);
    try std.testing.expectEqual(@as(u32, 7), result.packet.value);
}

test "zix udp: FeedbackResult, has exactly three tags" {
    const Tag = std.meta.Tag(FeedbackResult(TestPacket));

    try std.testing.expectEqual(@as(usize, 3), @typeInfo(Tag).@"enum".field_names.len);
}

test "zix udp: FeedbackResult, one Packet yields one type" {
    try std.testing.expect(FeedbackResult(TestPacket) == FeedbackResult(TestPacket));
}

