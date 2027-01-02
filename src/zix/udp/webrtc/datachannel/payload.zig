//! ZIX Webrtc datachannel payload
//!
//! ### file: src/zix/udp/webrtc/datachannel/payload.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! WebRTC data channel payload identifiers (RFC 8831 6.6 and 8, RFC 8832 8.1).
//!
//! ### note:
//!
//! - SCTP refuses to carry a DATA chunk with no payload (RFC 9260 3.3.1), so an empty string or
//!   an empty buffer cannot be sent as itself. RFC 8831 6.6 sends one zero byte and puts the
//!   emptiness in the identifier instead. A receiver that hands that byte to the application is
//!   delivering a one-byte message the sender never wrote, which is why `read` drops it.
//! - The two partial identifiers, 52 and 54, are deprecated. They carried a fragmentation scheme
//!   that SCTP's own fragmentation replaced. RFC 8831 6.6 says an unsupported identifier closes
//!   the channel, so they are refused here rather than guessed at.
//! - DCEP rides the same stream as user data and is told apart only by this number, so nothing
//!   else may be sent under it (RFC 8832 6).
//! - Nothing here validates UTF-8. The identifier says a string was sent, and checking that the
//!   bytes really are one belongs to whatever hands them to an application.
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

pub const Error = error{
    /// Not an identifier this endpoint carries, so the channel has to close (RFC 8831 6.6).
    ZixWebrtc_DatachannelPayload_UnsupportedIdentifier,
};

/// The one byte an empty message travels as.
pub const EMPTY_PAYLOAD: [1]u8 = .{0};

/// One user message, as the application sees it.
pub const Message = @import("payload/Message.zig");

/// The identifiers a data channel may carry.
pub const Identifier = @import("payload/identifier.zig").Identifier;

/// What the application handed over, before its length decides the identifier.
pub const Kind = @import("payload/kind.zig").Kind;

/// The identifier a message goes out under.
///
/// Note:
/// - The length decides between the plain identifier and its empty variant, so a caller never
///   picks one directly.
///
/// Param:
/// kind - Kind
/// payload_len - usize (length of the application's own bytes, before the empty convention)
///
/// Return:
/// - Identifier
pub fn identifierFor(kind: Kind, payload_len: usize) Identifier {
    return switch (kind) {
        .STRING => if (payload_len == 0) .STRING_EMPTY else .STRING,
        .BINARY => if (payload_len == 0) .BINARY_EMPTY else .BINARY,
    };
}

/// The bytes to actually put on the wire for a message.
///
/// Param:
/// payload - []const u8 (the application's own bytes)
///
/// Return:
/// - []const u8, the payload itself, or the single zero byte when it was empty
pub fn payloadFor(payload: []const u8) []const u8 {
    if (payload.len == 0) return &EMPTY_PAYLOAD;

    return payload;
}

/// Whether an identifier belongs to DCEP rather than to the application.
///
/// Param:
/// identifier - u32 (the payload protocol identifier a DATA chunk carried)
///
/// Return:
/// - bool
pub fn isControl(identifier: u32) bool {
    return identifier == @backingInt(Identifier.DCEP);
}

/// Read a message that arrived.
///
/// Note:
/// - An empty identifier yields an empty payload whatever came with it, so the caller never has
///   to know about the zero byte.
///
/// Param:
/// identifier - u32 (the payload protocol identifier a DATA chunk carried)
/// payload - []const u8 (borrowed, the message as it arrived)
///
/// Return:
/// - Message borrowing `payload`
/// - error.UnsupportedIdentifier for DCEP, for the two deprecated identifiers, and for anything
///   unregistered
pub fn read(identifier: u32, payload: []const u8) Error!Message {
    const known: Identifier = @fromBackingInt(@intCast(identifier));

    // Everything else is DCEP, one of the two deprecated partial identifiers, or a number this
    // endpoint never registered, and all three close the channel.
    return switch (known) {
        .STRING => .{
            .kind = .STRING,
            .payload = payload,
        },
        .BINARY => .{
            .kind = .BINARY,
            .payload = payload,
        },
        .STRING_EMPTY => .{
            .kind = .STRING,
            .payload = "",
        },
        .BINARY_EMPTY => .{
            .kind = .BINARY,
            .payload = "",
        },
        else => Error.ZixWebrtc_DatachannelPayload_UnsupportedIdentifier,
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc datachannel: payload payloadFor, an empty message goes out as one zero byte" {
    const wire = payloadFor("");

    try std.testing.expectEqual(@as(usize, 1), wire.len);
    try std.testing.expectEqual(@as(u8, 0), wire[0]);
}

test "zix webrtc datachannel: payload payloadFor, a non-empty message goes out untouched" {
    const wire = payloadFor("hello");

    try std.testing.expectEqualStrings("hello", wire);
}

test "zix webrtc datachannel: payload isControl, only DCEP is control" {
    try std.testing.expect(isControl(50));
    try std.testing.expect(!isControl(51));
    try std.testing.expect(!isControl(53));
    try std.testing.expect(!isControl(0));
}

test "zix webrtc datachannel: payload read, an empty identifier ignores its bytes" {
    // A peer that sends more than the one byte is still saying the message is empty, and
    // handing those bytes on would invent a message the sender did not write.
    const message = try read(56, "not empty");

    try std.testing.expectEqual(@as(usize, 0), message.payload.len);
}

test "zix webrtc datachannel: payload read, a deprecated partial identifier is refused" {
    try std.testing.expectError(
        error.ZixWebrtc_DatachannelPayload_UnsupportedIdentifier,
        read(52, "x"),
    );
    try std.testing.expectError(
        error.ZixWebrtc_DatachannelPayload_UnsupportedIdentifier,
        read(54, "x"),
    );
}

test "zix webrtc datachannel: payload read, DCEP is not user data" {
    try std.testing.expectError(
        error.ZixWebrtc_DatachannelPayload_UnsupportedIdentifier,
        read(50, "x"),
    );
}

test "zix webrtc datachannel: payload read, an unregistered identifier is refused" {
    try std.testing.expectError(
        error.ZixWebrtc_DatachannelPayload_UnsupportedIdentifier,
        read(0, "x"),
    );
    try std.testing.expectError(
        error.ZixWebrtc_DatachannelPayload_UnsupportedIdentifier,
        read(55, "x"),
    );
    try std.testing.expectError(
        error.ZixWebrtc_DatachannelPayload_UnsupportedIdentifier,
        read(4_242, "x"),
    );
}

