//! ZIX Webrtc datachannel dcep
//!
//! ### file: src/zix/udp/webrtc/datachannel/dcep.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Data Channel Establishment Protocol messages (RFC 8832 5).
//!
//! ### note:
//!
//! - Both messages travel as ordinary user data on the channel's own stream, under the DCEP
//!   payload protocol identifier. That identifier is the only thing separating them from
//!   application messages, so nothing else may be sent under it (RFC 8832 6).
//! - The channel type packs two independent choices into one byte: bit 0x80 is unordered, and
//!   the low bits pick full reliability, a retransmission limit, or a lifetime. Reading it as a
//!   flat list of six values works, and then a seventh value nobody expected is unreadable.
//! - The reliability parameter means nothing on a fully reliable channel and MUST be ignored
//!   there (RFC 8832 5.1 Table 1), so the value that arrives with one is not worth carrying up.
//! - A message is read whole or not at all. Label and protocol lengths that do not add up to the
//!   bytes present are a framing error, which RFC 8832 7 says closes the channel rather than
//!   being repaired by guessing.
//! - Neither field is checked for UTF-8 here. They are carried as bytes, and whatever hands a
//!   label to an application is where that check belongs.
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
    /// The label and protocol lengths do not match the bytes that came with them.
    ZixWebrtc_DatachannelDcep_BadLength,
    /// The output buffer is too small.
    ZixWebrtc_DatachannelDcep_NoSpace,
    /// Fewer bytes than the message needs.
    ZixWebrtc_DatachannelDcep_Truncated,
    /// A channel type outside the six RFC 8832 5.1 defines.
    ZixWebrtc_DatachannelDcep_UnknownChannelType,
    /// A message type this endpoint does not implement.
    ZixWebrtc_DatachannelDcep_UnknownMessageType,
};

/// Message type, channel type, priority, reliability parameter, and the two length fields.
pub const OPEN_FIXED_LEN: usize = 12;

/// The whole of a DATA_CHANNEL_ACK.
pub const ACK_LEN: usize = 1;

/// Longest label or protocol the length field can describe.
pub const MAX_FIELD_LEN: usize = std.math.maxInt(u16);

/// Set on a channel type that delivers without waiting for earlier messages.
pub const UNORDERED_FLAG: u8 = 0x80;

/// A DATA_CHANNEL_OPEN as it arrived or as it will go out.
pub const Open = @import("dcep/Open.zig");

/// What a DCEP message is (RFC 8832 8.2.1).
pub const MessageType = @import("dcep/message_type.zig").MessageType;

/// How a channel behaves, as one byte (RFC 8832 8.2.2).
pub const ChannelType = @import("dcep/channel_type.zig").ChannelType;

/// The four priorities RFC 8831 6.4 says to use.
pub const Priority = @import("dcep/priority.zig").Priority;

/// What kind of message a DCEP payload holds.
///
/// Param:
/// message - []const u8 (one whole DCEP message)
///
/// Return:
/// - MessageType
/// - Error.ZixWebrtc_DatachannelDcep_Truncated if the payload is empty
pub fn messageType(message: []const u8) Error!MessageType {
    if (message.len == 0) return Error.ZixWebrtc_DatachannelDcep_Truncated;

    return @fromBackingInt(@intCast(message[0]));
}

/// Read a DATA_CHANNEL_OPEN.
///
/// Note:
/// - The channel type is checked here, because a channel opened on a type this endpoint cannot
///   honour would send under the wrong reliability for as long as it lived.
///
/// Param:
/// message - []const u8 (one whole DCEP message, message type byte included)
///
/// Return:
/// - Open borrowing `message`
/// - Error.ZixWebrtc_DatachannelDcep_Truncated if the message is shorter than its fixed part
/// - Error.ZixWebrtc_DatachannelDcep_BadLength if the two length fields do not account for the
///   rest of it exactly
/// - Error.ZixWebrtc_DatachannelDcep_UnknownMessageType if it is not a DATA_CHANNEL_OPEN
/// - Error.ZixWebrtc_DatachannelDcep_UnknownChannelType
pub fn readOpen(message: []const u8) Error!Open {
    if (message.len < OPEN_FIXED_LEN) return Error.ZixWebrtc_DatachannelDcep_Truncated;
    if ((try messageType(
        message,
    )) != .OPEN) return Error.ZixWebrtc_DatachannelDcep_UnknownMessageType;

    const channel_type: ChannelType = @fromBackingInt(@intCast(message[1]));

    if (!isKnownChannelType(
        channel_type,
    )) return Error.ZixWebrtc_DatachannelDcep_UnknownChannelType;

    const label_len = std.mem.readInt(u16, message[8..10], .big);
    const protocol_len = std.mem.readInt(u16, message[10..12], .big);
    const total = OPEN_FIXED_LEN + @as(usize, label_len) + @as(usize, protocol_len);

    if (message.len != total) return Error.ZixWebrtc_DatachannelDcep_BadLength;

    return .{
        .channel_type = channel_type,
        .priority = std.mem.readInt(u16, message[2..4], .big),
        .reliability_parameter = std.mem.readInt(u32, message[4..8], .big),
        .label = message[OPEN_FIXED_LEN..][0..label_len],
        .protocol = message[OPEN_FIXED_LEN + label_len ..][0..protocol_len],
    };
}

/// How many bytes a DATA_CHANNEL_OPEN will take.
///
/// Param:
/// open - Open
///
/// Return:
/// - usize
pub fn openLen(open: Open) usize {
    return OPEN_FIXED_LEN + open.label.len + open.protocol.len;
}

/// Write a DATA_CHANNEL_OPEN.
///
/// Param:
/// out - []u8 (buffer to write into, from its start)
/// open - Open
///
/// Return:
/// - []const u8, the whole message
/// - Error.ZixWebrtc_DatachannelDcep_NoSpace if `out` cannot hold it
/// - Error.ZixWebrtc_DatachannelDcep_BadLength if the label or the protocol is longer than its
///   length field
/// - Error.ZixWebrtc_DatachannelDcep_UnknownChannelType
pub fn writeOpen(out: []u8, open: Open) Error![]const u8 {
    if (open.label.len > MAX_FIELD_LEN) return Error.ZixWebrtc_DatachannelDcep_BadLength;
    if (open.protocol.len > MAX_FIELD_LEN) return Error.ZixWebrtc_DatachannelDcep_BadLength;
    if (!isKnownChannelType(
        open.channel_type,
    )) return Error.ZixWebrtc_DatachannelDcep_UnknownChannelType;

    const total = openLen(open);

    if (out.len < total) return Error.ZixWebrtc_DatachannelDcep_NoSpace;

    out[0] = @backingInt(MessageType.OPEN);
    out[1] = @backingInt(open.channel_type);
    std.mem.writeInt(u16, out[2..4], open.priority, .big);
    std.mem.writeInt(u32, out[4..8], open.reliability_parameter, .big);
    std.mem.writeInt(u16, out[8..10], @intCast(open.label.len), .big);
    std.mem.writeInt(u16, out[10..12], @intCast(open.protocol.len), .big);
    @memcpy(out[OPEN_FIXED_LEN..][0..open.label.len], open.label);
    @memcpy(out[OPEN_FIXED_LEN + open.label.len ..][0..open.protocol.len], open.protocol);

    return out[0..total];
}

/// Write a DATA_CHANNEL_ACK.
///
/// Param:
/// out - []u8 (buffer to write into, from its start)
///
/// Return:
/// - []const u8, the whole message
/// - Error.ZixWebrtc_DatachannelDcep_NoSpace
pub fn writeAck(out: []u8) Error![]const u8 {
    if (out.len < ACK_LEN) return Error.ZixWebrtc_DatachannelDcep_NoSpace;

    out[0] = @backingInt(MessageType.ACK);

    return out[0..ACK_LEN];
}

/// Whether a channel type is one of the six RFC 8832 5.1 defines.
///
/// Param:
/// channel_type - ChannelType
///
/// Return:
/// - bool
pub fn isKnownChannelType(channel_type: ChannelType) bool {
    return switch (channel_type) {
        .RELIABLE,
        .PARTIAL_RELIABLE_REXMIT,
        .PARTIAL_RELIABLE_TIMED,
        .RELIABLE_UNORDERED,
        .PARTIAL_RELIABLE_REXMIT_UNORDERED,
        .PARTIAL_RELIABLE_TIMED_UNORDERED,
        => true,
        else => false,
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

/// A DATA_CHANNEL_OPEN for an unordered channel that retransmits twice, label "chat", no
/// protocol. Built by hand from RFC 8832 5.1 rather than by this file's own writer.
const sample_open: [16]u8 = .{
    0x03, 0x81, 0x01, 0x00,
    0x00, 0x00, 0x00, 0x02,
    0x00, 0x04, 0x00, 0x00,
    'c',  'h',  'a',  't',
};

test "zix webrtc datachannel: dcep messageType, an empty payload is truncated" {
    try std.testing.expectError(error.ZixWebrtc_DatachannelDcep_Truncated, messageType(""));
}

test "zix webrtc datachannel: dcep readOpen, a label and a protocol both come back" {
    var buf: [64]u8 = undefined;
    const message = try writeOpen(&buf, .{
        .channel_type = .RELIABLE,
        .priority = 256,
        .reliability_parameter = 0,
        .label = "files",
        .protocol = "zix",
    });

    const open = try readOpen(message);

    try std.testing.expectEqualStrings("files", open.label);
    try std.testing.expectEqualStrings("zix", open.protocol);
}

test "zix webrtc datachannel: dcep readOpen, a message below the fixed part is refused" {
    try std.testing.expectError(
        error.ZixWebrtc_DatachannelDcep_Truncated,
        readOpen(sample_open[0..11]),
    );
}

test "zix webrtc datachannel: dcep readOpen, a label length past the end is a framing error" {
    var message = sample_open;
    std.mem.writeInt(u16, message[8..10], 40, .big);

    try std.testing.expectError(error.ZixWebrtc_DatachannelDcep_BadLength, readOpen(&message));
}

test "zix webrtc datachannel: dcep readOpen, trailing bytes are a framing error" {
    var message: [17]u8 = undefined;
    @memcpy(message[0..16], &sample_open);
    message[16] = 0xFF;

    // The lengths account for 16 bytes and 17 arrived, which RFC 8832 7 treats as an error
    // rather than something to read past.
    try std.testing.expectError(error.ZixWebrtc_DatachannelDcep_BadLength, readOpen(&message));
}

test "zix webrtc datachannel: dcep readOpen, an ack is not an open" {
    var buf: [ACK_LEN]u8 = undefined;
    const ack = try writeAck(&buf);

    try std.testing.expectError(error.ZixWebrtc_DatachannelDcep_Truncated, readOpen(ack));
}

test "zix webrtc datachannel: dcep readOpen, a channel type outside the six is refused" {
    var message = sample_open;
    message[1] = 0x03;

    try std.testing.expectError(
        error.ZixWebrtc_DatachannelDcep_UnknownChannelType,
        readOpen(&message),
    );
}

test "zix webrtc datachannel: dcep readOpen, a message type that is unknown is refused" {
    var message = sample_open;
    message[0] = 0x04;

    try std.testing.expectError(
        error.ZixWebrtc_DatachannelDcep_UnknownMessageType,
        readOpen(&message),
    );
}

test "zix webrtc datachannel: dcep writeOpen, the bytes match the hand-built sample" {
    var buf: [32]u8 = undefined;
    const message = try writeOpen(&buf, .{
        .channel_type = .PARTIAL_RELIABLE_REXMIT_UNORDERED,
        .priority = 256,
        .reliability_parameter = 2,
        .label = "chat",
        .protocol = "",
    });

    try std.testing.expectEqualSlices(u8, &sample_open, message);
}

test "zix webrtc datachannel: dcep writeOpen, a buffer one byte short errors" {
    var buf: [15]u8 = undefined;

    try std.testing.expectError(error.ZixWebrtc_DatachannelDcep_NoSpace, writeOpen(&buf, .{
        .channel_type = .RELIABLE,
        .priority = 256,
        .reliability_parameter = 0,
        .label = "chat",
        .protocol = "",
    }));
}

test "zix webrtc datachannel: dcep writeAck, an empty buffer errors" {
    var buf: [0]u8 = undefined;

    try std.testing.expectError(error.ZixWebrtc_DatachannelDcep_NoSpace, writeAck(&buf));
}

test "zix webrtc datachannel: dcep isKnownChannelType, the six defined values pass" {
    try std.testing.expect(isKnownChannelType(.RELIABLE));
    try std.testing.expect(isKnownChannelType(.PARTIAL_RELIABLE_REXMIT));
    try std.testing.expect(isKnownChannelType(.PARTIAL_RELIABLE_TIMED));
    try std.testing.expect(isKnownChannelType(.RELIABLE_UNORDERED));
    try std.testing.expect(isKnownChannelType(.PARTIAL_RELIABLE_REXMIT_UNORDERED));
    try std.testing.expect(isKnownChannelType(.PARTIAL_RELIABLE_TIMED_UNORDERED));
    try std.testing.expect(!isKnownChannelType(@fromBackingInt(@intCast(0x03))));
    try std.testing.expect(!isKnownChannelType(@fromBackingInt(@intCast(0x7F))));
}

