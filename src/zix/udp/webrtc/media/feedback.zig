//! ZIX Webrtc media feedback
//!
//! ### file: src/zix/udp/webrtc/media/feedback.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! RTCP feedback packets (RFC 4585 6).
//!
//! ### note:
//!
//! - Both types share one body: the sender's own identifier, the identifier of the stream being
//!   complained about, and then a format-specific block. The format lives in the count field of
//!   the common header, not in a byte of its own.
//! - A NACK entry names 17 sequence numbers, not one. The packet identifier is the first missing
//!   number and the 16-bit bitmask covers the next 16 after it, LOWEST bit nearest. Reading only
//!   the identifier drops most of what the peer asked for.
//! - Sequence numbers wrap at 65536, so a bitmask can cover a run that crosses the wrap. Every
//!   comparison here is wrapping on purpose, and a run is measured as a distance rather than by
//!   whether one number is larger than another.
//! - zix carries no codecs, so a picture loss indication is forwarded to whoever is sending the
//!   media and never acted on locally. There is nothing here that encodes or drops a frame.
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
const rtcp = @import("rtcp.zig");

// --------------------------------------------------------- //
// Private:

/// Write a feedback packet header and its two identifiers.
fn writeFeedback(
    out: []u8,
    packet_type: rtcp.PacketType,
    format: u5,
    sender_ssrc: u32,
    media_ssrc: u32,
    fci_len: usize,
) WriteError![]const u8 {
    const total = HEADER_LEN + fci_len;

    if (out.len < total) return WriteError.ZixWebrtc_MediaFeedback_NoSpace;

    rtcp.writeHeader(
        out,
        packet_type,
        format,
        total - rtcp.HEADER_LEN,
    ) catch |err| switch (err) {
        else => return WriteError.ZixWebrtc_MediaFeedback_NoSpace,
    };
    std.mem.writeInt(u32, out[rtcp.HEADER_LEN..][0..4], sender_ssrc, .big);
    std.mem.writeInt(u32, out[rtcp.HEADER_LEN + 4 ..][0..4], media_ssrc, .big);

    return out[0..total];
}

// --------------------------------------------------------- //
// Public:

/// What `writeFeedback` can raise.
pub const WriteError = error{
    /// A buffer handed in is too small for what had to go in it.
    ZixWebrtc_MediaFeedback_NoSpace,
};

pub const Error = WriteError || error{
    /// A NACK was asked for with no lost packet to name.
    ZixWebrtc_MediaFeedback_NothingMissing,
    /// Shorter than the two identifiers need, or the block does not divide evenly.
    ZixWebrtc_MediaFeedback_Truncated,
    /// A packet that is not RTPFB or PSFB.
    ZixWebrtc_MediaFeedback_WrongType,
};

/// Common header, the sender identifier, and the media identifier (RFC 4585 6.1).
pub const HEADER_LEN: usize = rtcp.HEADER_LEN + 8;

/// Bytes one NACK entry takes (RFC 4585 6.2.1).
pub const NACK_ENTRY_LEN: usize = 4;

/// How many sequence numbers past the first one entry's bitmask reaches.
pub const NACK_BITMASK_REACH: u16 = 16;

/// One feedback packet, borrowed from the datagram it came in.
pub const Feedback = @import("feedback/Feedback.zig");

/// One NACK entry: a first missing sequence number and a mask of the 16 that follow.
pub const Nack = @import("feedback/Nack.zig");

/// A walk over the sequence numbers one NACK entry names.
pub const Lost = @import("feedback/Lost.zig");

/// A walk over the NACK entries in one feedback packet.
pub const Entries = @import("feedback/Entries.zig");

/// Transport layer feedback formats (RFC 4585 6.2).
pub const TransportFormat = @import("feedback/transport_format.zig").TransportFormat;

/// Payload specific feedback formats (RFC 4585 6.3).
pub const PayloadFormat = @import("feedback/payload_format.zig").PayloadFormat;

/// Read a feedback packet body.
///
/// Param:
/// packet - rtcp.Packet (as rtcp.Iterator hands it over)
///
/// Return:
/// - Feedback borrowing the packet
/// - Error.ZixWebrtc_MediaFeedback_WrongType, Error.ZixWebrtc_MediaFeedback_Truncated
pub fn read(packet: rtcp.Packet) Error!Feedback {
    switch (packet.packet_type) {
        .RTPFB, .PSFB => {},
        else => return Error.ZixWebrtc_MediaFeedback_WrongType,
    }

    if (packet.body.len < 8) return Error.ZixWebrtc_MediaFeedback_Truncated;

    return .{
        .sender_ssrc = std.mem.readInt(u32, packet.body[0..4], .big),
        .media_ssrc = std.mem.readInt(u32, packet.body[4..8], .big),
        .fci = packet.body[8..],
    };
}

/// The transport format a packet names, from the count field.
///
/// Param:
/// packet - rtcp.Packet
///
/// Return:
/// - TransportFormat
/// - Error.ZixWebrtc_MediaFeedback_WrongType when the packet is not RTPFB
pub fn transportFormat(packet: rtcp.Packet) Error!TransportFormat {
    if (packet.packet_type != .RTPFB) return Error.ZixWebrtc_MediaFeedback_WrongType;

    return @fromBackingInt(@intCast(packet.count));
}

/// The payload format a packet names, from the count field.
///
/// Param:
/// packet - rtcp.Packet
///
/// Return:
/// - PayloadFormat
/// - Error.ZixWebrtc_MediaFeedback_WrongType when the packet is not PSFB
pub fn payloadFormat(packet: rtcp.Packet) Error!PayloadFormat {
    if (packet.packet_type != .PSFB) return Error.ZixWebrtc_MediaFeedback_WrongType;

    return @fromBackingInt(@intCast(packet.count));
}

/// Open a walk over a NACK packet's entries.
///
/// Param:
/// feedback - Feedback (already read from an RTPFB packet with format NACK)
///
/// Return:
/// - Entries borrowing the packet
/// - Error.ZixWebrtc_MediaFeedback_Truncated when the block does not divide into whole entries
pub fn nackEntries(feedback: Feedback) Error!Entries {
    if (feedback.fci.len % NACK_ENTRY_LEN != 0) return Error.ZixWebrtc_MediaFeedback_Truncated;
    if (feedback.fci.len == 0) return Error.ZixWebrtc_MediaFeedback_Truncated;

    return .{ .fci = feedback.fci };
}

/// Write a picture loss indication (RFC 4585 6.3.1).
///
/// Param:
/// out - []u8 (buffer to write into, from its start)
/// sender_ssrc - u32 (this endpoint's own identifier)
/// media_ssrc - u32 (the stream a keyframe is wanted for)
///
/// Return:
/// - []const u8 of exactly HEADER_LEN bytes
/// - Error.ZixWebrtc_MediaFeedback_NoSpace
pub fn writePictureLoss(
    out: []u8,
    sender_ssrc: u32,
    media_ssrc: u32,
) WriteError![]const u8 {
    return writeFeedback(
        out,
        .PSFB,
        @backingInt(PayloadFormat.PLI),
        sender_ssrc,
        media_ssrc,
        0,
    );
}

/// Write a NACK naming a set of missing sequence numbers (RFC 4585 6.2.1).
///
/// Note:
/// - Entries are packed greedily: each one covers its first number and any of the following 16.
///   A run of 17 consecutive losses is one entry, and 17 losses spread out is 17 entries.
/// - The input must be sorted in the order the numbers were expected. Unsorted input still
///   writes a valid packet, it just wastes entries.
///
/// Param:
/// out - []u8 (buffer to write into, from its start)
/// sender_ssrc - u32
/// media_ssrc - u32
/// missing - []const u16 (at least one, sorted)
///
/// Return:
/// - []const u8
/// - Error.ZixWebrtc_MediaFeedback_NoSpace, Error.ZixWebrtc_MediaFeedback_NothingMissing
pub fn writeNack(
    out: []u8,
    sender_ssrc: u32,
    media_ssrc: u32,
    missing: []const u16,
) Error![]const u8 {
    if (missing.len == 0) return Error.ZixWebrtc_MediaFeedback_NothingMissing;
    if (out.len < HEADER_LEN) return Error.ZixWebrtc_MediaFeedback_NoSpace;

    var at = HEADER_LEN;
    var index: usize = 0;

    while (index < missing.len) {
        if (at + NACK_ENTRY_LEN > out.len) return Error.ZixWebrtc_MediaFeedback_NoSpace;

        const packet_id = missing[index];
        var bitmask: u16 = 0;

        index += 1;

        while (index < missing.len) : (index += 1) {
            const distance = missing[index] -% packet_id;

            if (distance == 0 or distance > NACK_BITMASK_REACH) break;

            bitmask |= @as(u16, 1) << @intCast(distance - 1);
        }

        std.mem.writeInt(u16, out[at..][0..2], packet_id, .big);
        std.mem.writeInt(u16, out[at + 2 ..][0..2], bitmask, .big);

        at += NACK_ENTRY_LEN;
    }

    _ = try writeFeedback(
        out,
        .RTPFB,
        @backingInt(TransportFormat.NACK),
        sender_ssrc,
        media_ssrc,
        at - HEADER_LEN,
    );

    return out[0..at];
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn firstPacket(compound: []const u8) !rtcp.Packet {
    var walk = try rtcp.begin(compound);

    return walk.next() orelse error.TestUnexpectedResult;
}

test "zix webrtc media: feedback read, a packet that is not feedback is refused" {
    const receiver_report = [_]u8{ 0x80, 201, 0x00, 0x01, 0xDE, 0xAD, 0xBE, 0xEF };

    try std.testing.expectError(
        error.ZixWebrtc_MediaFeedback_WrongType,
        read(try firstPacket(&receiver_report)),
    );
    try std.testing.expectError(
        error.ZixWebrtc_MediaFeedback_WrongType,
        transportFormat(try firstPacket(&receiver_report)),
    );
    try std.testing.expectError(
        error.ZixWebrtc_MediaFeedback_WrongType,
        payloadFormat(try firstPacket(&receiver_report)),
    );
}

test "zix webrtc media: feedback read, a body too short for both identifiers is refused" {
    const stub = [_]u8{ 0x81, 205, 0x00, 0x01, 0xDE, 0xAD, 0xBE, 0xEF };

    try std.testing.expectError(
        error.ZixWebrtc_MediaFeedback_Truncated,
        read(try firstPacket(&stub)),
    );
}

test "zix webrtc media: feedback writeNack, a consecutive run packs into one entry" {
    var buf: [32]u8 = undefined;
    const missing = [_]u16{ 100, 101, 102, 103 };
    const written = try writeNack(&buf, 1, 2, &missing);

    try std.testing.expectEqual(HEADER_LEN + NACK_ENTRY_LEN, written.len);

    var entries = try nackEntries(try read(try firstPacket(written)));
    const entry = entries.next().?;

    try std.testing.expectEqual(@as(u16, 100), entry.packet_id);
    try std.testing.expectEqual(@as(u16, 0x0007), entry.bitmask);
    try std.testing.expect(entries.next() == null);

    for (missing) |sequence| try std.testing.expect(entry.reports(sequence));
}

test "zix webrtc media: feedback writeNack, a gap past the mask reach starts a second entry" {
    var buf: [32]u8 = undefined;
    const written = try writeNack(&buf, 1, 2, &.{ 100, 117 });

    try std.testing.expectEqual(HEADER_LEN + 2 * NACK_ENTRY_LEN, written.len);

    var entries = try nackEntries(try read(try firstPacket(written)));

    try std.testing.expectEqual(@as(u16, 100), entries.next().?.packet_id);
    try std.testing.expectEqual(@as(u16, 117), entries.next().?.packet_id);
    try std.testing.expect(entries.next() == null);
}

test "zix webrtc media: feedback writeNack, the last number the mask can reach needs one entry" {
    var buf: [32]u8 = undefined;
    const written = try writeNack(&buf, 1, 2, &.{ 100, 116 });

    try std.testing.expectEqual(HEADER_LEN + NACK_ENTRY_LEN, written.len);

    var entries = try nackEntries(try read(try firstPacket(written)));
    try std.testing.expectEqual(@as(u16, 0x8000), entries.next().?.bitmask);
}

test "zix webrtc media: feedback writeNack, what was written reads back the same numbers" {
    var buf: [64]u8 = undefined;
    const missing = [_]u16{ 10, 11, 40, 41, 42, 300 };
    const written = try writeNack(&buf, 0xAAAA, 0xBBBB, &missing);

    var entries = try nackEntries(try read(try firstPacket(written)));
    var seen: [8]u16 = undefined;
    var count: usize = 0;

    while (entries.next()) |entry| {
        var walk = entry.lost();
        while (walk.next()) |sequence| {
            seen[count] = sequence;
            count += 1;
        }
    }

    try std.testing.expectEqualSlices(u16, &missing, seen[0..count]);
}

test "zix webrtc media: feedback writeNack, the limits are refused" {
    var buf: [64]u8 = undefined;

    try std.testing.expectError(
        error.ZixWebrtc_MediaFeedback_NothingMissing,
        writeNack(&buf, 1, 2, &.{}),
    );
    try std.testing.expectError(
        error.ZixWebrtc_MediaFeedback_NoSpace,
        writeNack(buf[0..HEADER_LEN], 1, 2, &.{1}),
    );
    try std.testing.expectError(
        error.ZixWebrtc_MediaFeedback_NoSpace,
        writeNack(buf[0..8], 1, 2, &.{1}),
    );
}

test "zix webrtc media: feedback writePictureLoss, a short buffer errors" {
    var buf: [HEADER_LEN - 1]u8 = undefined;

    try std.testing.expectError(
        error.ZixWebrtc_MediaFeedback_NoSpace,
        writePictureLoss(&buf, 1, 2),
    );
}

test "zix webrtc media: feedback, an unregistered format still reads" {
    var buf: [16]u8 = undefined;
    _ = try writePictureLoss(&buf, 1, 2);

    buf[0] = (buf[0] & 0xE0) | 9;

    const packet = try firstPacket(buf[0..HEADER_LEN]);
    try std.testing.expectEqual(@as(u5, 9), @backingInt(try payloadFormat(packet)));
}

