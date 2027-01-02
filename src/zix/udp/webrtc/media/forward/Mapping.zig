//! ZIX Webrtc media forward Mapping
//!
//! ### file: src/zix/udp/webrtc/media/forward/Mapping.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! How one source's numbering is presented to one destination.
//!
//! ### note:
//!
//! - The offsets are wrapping, which is what lets one output stream stay continuous across a
//!   source that starts wherever RTP happened to start it.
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
const exporter = @import("tlz").Dtls.exporter;
const forward = @import("../forward.zig");
const rtp = @import("../rtp.zig");
const srtp = @import("../srtp.zig");
const srtp_key = @import("../srtp_key.zig");

// --------------------------------------------------------- //
// Fields:

/// The stream identifier every forwarded packet carries.
ssrc: u32,
/// Added to each incoming sequence number.
sequence_offset: u16 = 0,
/// Added to each incoming timestamp.
timestamp_offset: u32 = 0,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// The sequence number a forwarded packet carries.
///
/// Param:
/// source_sequence - u16
///
/// Return:
/// - u16
pub fn sequenceFor(self: Self, source_sequence: u16) u16 {
    return source_sequence +% self.sequence_offset;
}

/// The timestamp a forwarded packet carries.
///
/// Param:
/// source_timestamp - u32
///
/// Return:
/// - u32
pub fn timestampFor(self: Self, source_timestamp: u32) u32 {
    return source_timestamp +% self.timestamp_offset;
}

/// The source's own sequence number, from one a destination named.
///
/// Note:
/// - This is the direction a retransmission request travels. A peer NACKs the number it saw,
///   and the packet to resend is held under the number the source sent.
///
/// Param:
/// forwarded_sequence - u16
///
/// Return:
/// - u16
pub fn sourceSequence(self: Self, forwarded_sequence: u16) u16 {
    return forwarded_sequence -% self.sequence_offset;
}

/// The offsets that make `first_forwarded` the number `first_source` comes out as.
///
/// Note:
/// - What a forwarder computes when it switches which source feeds one output stream: the
///   new source picks up exactly where the old one stopped.
///
/// Param:
/// ssrc - u32 (the identifier the output stream keeps)
/// first_source - rtp.Header (the first packet of the new source)
/// next_sequence - u16 (the number the output stream is due to send)
/// next_timestamp - u32 (the timestamp the output stream is due to send)
///
/// Return:
/// - Mapping
pub fn continuing(
    ssrc: u32,
    first_source: rtp.Header,
    next_sequence: u16,
    next_timestamp: u32,
) Self {
    return .{
        .ssrc = ssrc,
        .sequence_offset = next_sequence -% first_source.sequence,
        .timestamp_offset = next_timestamp -% first_source.timestamp,
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const SENDER_MASTER_KEY: [srtp_key.MASTER_KEY_LEN]u8 = @splat(0x11);
const SENDER_MASTER_SALT: [srtp_key.MASTER_SALT_LEN]u8 = @splat(0x22);
const RECEIVER_MASTER_KEY: [srtp_key.MASTER_KEY_LEN]u8 = @splat(0x33);
const RECEIVER_MASTER_SALT: [srtp_key.MASTER_SALT_LEN]u8 = @splat(0x44);

/// One sender, the forwarder in the middle, and one receiver, each keyed as its own association.
const Relay = struct {
    /// The sending peer, which protects with its own key.
    sender: srtp.Session,
    /// The forwarder's view of the sending peer.
    inbound: srtp.Session,
    /// The forwarder's view of the receiving peer.
    outbound: srtp.Session,
    /// The receiving peer, which opens with its own key.
    receiver: srtp.Session,

    fn open(negotiated: exporter.SrtpProfile) !Relay {
        return .{
            .sender = try srtp.Session.init(negotiated, SENDER_MASTER_KEY, SENDER_MASTER_SALT),
            .inbound = try srtp.Session.init(negotiated, SENDER_MASTER_KEY, SENDER_MASTER_SALT),
            .outbound = try srtp.Session.init(
                negotiated,
                RECEIVER_MASTER_KEY,
                RECEIVER_MASTER_SALT,
            ),
            .receiver = try srtp.Session.init(
                negotiated,
                RECEIVER_MASTER_KEY,
                RECEIVER_MASTER_SALT,
            ),
        };
    }
};

/// Protect one packet as the sending peer would, into `buffer`.
fn sent(
    relay_pair: *Relay,
    buffer: []u8,
    sequence: u16,
    timestamp: u32,
    payload: []const u8,
) ![]const u8 {
    const written = try rtp.write(buffer, .{
        .payload_type = 96,
        .sequence = sequence,
        .timestamp = timestamp,
        .ssrc = 0x1111_1111,
    }, payload);

    return relay_pair.sender.protect(buffer, written.len);
}

test "zix webrtc media: forward mapping, an offset renumbers both ways" {
    const mapping = Self{
        .ssrc = 7,
        .sequence_offset = 1000,
        .timestamp_offset = 90000,
    };

    try std.testing.expectEqual(@as(u16, 1100), mapping.sequenceFor(100));
    try std.testing.expectEqual(@as(u32, 99000), mapping.timestampFor(9000));

    // And back the way a retransmission request travels.
    try std.testing.expectEqual(@as(u16, 100), mapping.sourceSequence(1100));
    try std.testing.expectEqual(@as(u16, 100), mapping.sourceSequence(mapping.sequenceFor(100)));
}

test "zix webrtc media: forward mapping, the offsets wrap with their fields" {
    const mapping = Self{
        .ssrc = 7,
        .sequence_offset = 10,
        .timestamp_offset = 10,
    };

    try std.testing.expectEqual(@as(u16, 5), mapping.sequenceFor(65531));
    try std.testing.expectEqual(@as(u32, 5), mapping.timestampFor(0xFFFFFFFB));
    try std.testing.expectEqual(@as(u16, 65531), mapping.sourceSequence(5));
}

test "zix webrtc media: forward mapping continuing, a new source continues the numbering" {
    // A layer switch: the output stream has sent up to 500 and is due to send 501, and the new
    // source happens to start its own numbering at 20000.
    const first = rtp.Header{
        .has_padding = false,
        .has_extension = false,
        .csrc_count = 0,
        .marker = false,
        .payload_type = 96,
        .sequence = 20000,
        .timestamp = 777000,
        .ssrc = 0x3333_3333,
    };

    const mapping = Self.continuing(0x2222_2222, first, 501, 45000);

    try std.testing.expectEqual(@as(u16, 501), mapping.sequenceFor(20000));
    try std.testing.expectEqual(@as(u32, 45000), mapping.timestampFor(777000));
    try std.testing.expectEqual(@as(u16, 502), mapping.sequenceFor(20001));
}

test "zix webrtc media: forward relay, a source switch is invisible downstream" {
    var pair = try Relay.open(.SRTP_AES128_CM_HMAC_SHA1_80);

    // The first source runs from 100, and the mapping leaves it alone.
    var buffer: [128]u8 = undefined;
    const first_protected = try sent(&pair, &buffer, 100, 9000, "first source");
    const first_forwarded = try forward.relay(
        &pair.inbound,
        &pair.outbound,
        .{ .ssrc = 0x2222_2222 },
        &buffer,
        first_protected.len,
    );

    var received: [128]u8 = undefined;
    @memcpy(received[0..first_forwarded.len], first_forwarded);
    const first_out = try rtp.read(
        try pair.receiver.unprotect(received[0..first_forwarded.len]),
    );

    try std.testing.expectEqual(@as(u16, 100), first_out.header.sequence);

    // A second source starts at 40000, and the mapping makes it look like 101.
    var second_pair = try Relay.open(.SRTP_AES128_CM_HMAC_SHA1_80);
    second_pair.outbound = pair.outbound;

    const switched = Self.continuing(0x2222_2222, .{
        .has_padding = false,
        .has_extension = false,
        .csrc_count = 0,
        .marker = false,
        .payload_type = 96,
        .sequence = 40000,
        .timestamp = 500000,
        .ssrc = 0x1111_1111,
    }, first_out.header.sequence + 1, first_out.header.timestamp + 3000);

    var second_buffer: [128]u8 = undefined;
    const second_protected = try sent(
        &second_pair,
        &second_buffer,
        40000,
        500000,
        "second source",
    );
    const second_forwarded = try forward.relay(
        &second_pair.inbound,
        &second_pair.outbound,
        switched,
        &second_buffer,
        second_protected.len,
    );

    @memcpy(received[0..second_forwarded.len], second_forwarded);
    const second_out = try rtp.read(
        try pair.receiver.unprotect(received[0..second_forwarded.len]),
    );

    // One continuous stream, from the receiver's side: same identifier, next number, clock moved
    // forward rather than jumping.
    try std.testing.expectEqual(@as(u32, 0x2222_2222), second_out.header.ssrc);
    try std.testing.expectEqual(@as(u16, 101), second_out.header.sequence);
    try std.testing.expectEqual(@as(u32, 12000), second_out.header.timestamp);
    try std.testing.expectEqualStrings("second source", second_out.payload);
}

