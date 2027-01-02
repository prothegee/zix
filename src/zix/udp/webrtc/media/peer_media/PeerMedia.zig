//! ZIX Webrtc media peer media PeerMedia
//!
//! ### file: src/zix/udp/webrtc/media/peer_media/PeerMedia.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One peer's media, both ways.
//!
//! ### note:
//!
//! Usage:
//! ```zig
//! var media = try PeerMedia.init(profile, keys);
//! const opened = try media.open(buffer, packet_len);
//!
//! const outgoing = try other_peer.media.sealFor(opened.header, other_buffer, opened.plain.len);
//! ```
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
const Opened = @import("Opened.zig");
const exporter = @import("tlz").Dtls.exporter;
const feedback = @import("../feedback.zig");
const forward = @import("../forward.zig");
const peer_media = @import("../peer_media.zig");
const route = @import("../route.zig");
const rtcp = @import("../rtcp.zig");
const rtp = @import("../rtp.zig");
const srtcp = @import("../srtcp.zig");
const stream_set = @import("../stream_set.zig");

// --------------------------------------------------------- //
// Fields:

negotiated: exporter.SrtpProfile,
/// Opens what this peer sends, keyed with the client write key.
inbound: stream_set.StreamSet,
/// Seals what goes to this peer, keyed with the server write key.
outbound: stream_set.StreamSet,
/// Opens the control packets this peer sends.
control_in: srtcp.Session,
/// Seals the control packets going to this peer.
control_out: srtcp.Session,
/// Which source feeds which of this peer's streams.
routes: route.Table,

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// Map a forward error onto the same condition of this module.
fn forwardError(err: forward.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_MediaForward_AuthenticationFailed => {
            return Error.ZixWebrtc_MediaPeerMedia_AuthenticationFailed;
        },
        error.ZixWebrtc_MediaForward_NoSpace => Error.ZixWebrtc_MediaPeerMedia_NoSpace,
        error.ZixWebrtc_MediaForward_Replayed => Error.ZixWebrtc_MediaPeerMedia_Replayed,
        error.ZixWebrtc_MediaForward_SegmentTooLong => {
            return Error.ZixWebrtc_MediaPeerMedia_SegmentTooLong;
        },
        error.ZixWebrtc_MediaForward_Truncated => Error.ZixWebrtc_MediaPeerMedia_Truncated,
        error.ZixWebrtc_MediaForward_UnsupportedVersion => {
            return Error.ZixWebrtc_MediaPeerMedia_UnsupportedVersion;
        },
    };
}

/// Map a Table error onto the same condition of this module.
fn tableError(err: route.Table.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_MediaRoute_TooManyRoutes => Error.ZixWebrtc_MediaPeerMedia_TooManyRoutes,
    };
}

/// Map a rtp error onto the same condition of this module.
fn rtpError(err: rtp.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_MediaRtp_Truncated => Error.ZixWebrtc_MediaPeerMedia_Truncated,
        error.ZixWebrtc_MediaRtp_UnsupportedVersion => {
            return Error.ZixWebrtc_MediaPeerMedia_UnsupportedVersion;
        },
    };
}

/// Map a Session error onto the same condition of this module.
fn sessionInitError(err: srtcp.Session.InitError) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_MediaSrtcp_UnsupportedProfile => {
            return Error.ZixWebrtc_MediaPeerMedia_UnsupportedProfile;
        },
    };
}

/// Map a Session error onto the same condition of this module.
fn sessionOpenError(err: srtcp.Session.OpenError) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_MediaSrtcp_AuthenticationFailed => {
            return Error.ZixWebrtc_MediaPeerMedia_AuthenticationFailed;
        },
        error.ZixWebrtc_MediaSrtcp_Replayed => Error.ZixWebrtc_MediaPeerMedia_Replayed,
        error.ZixWebrtc_MediaSrtcp_SegmentTooLong => {
            return Error.ZixWebrtc_MediaPeerMedia_SegmentTooLong;
        },
        error.ZixWebrtc_MediaSrtcp_Truncated => Error.ZixWebrtc_MediaPeerMedia_Truncated,
    };
}

/// Map a Session error onto the same condition of this module.
fn sessionProtectError(err: srtcp.Session.ProtectError) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_MediaSrtcp_IndexExhausted => {
            return Error.ZixWebrtc_MediaPeerMedia_IndexExhausted;
        },
        error.ZixWebrtc_MediaSrtcp_NoSpace => Error.ZixWebrtc_MediaPeerMedia_NoSpace,
        error.ZixWebrtc_MediaSrtcp_SegmentTooLong => {
            return Error.ZixWebrtc_MediaPeerMedia_SegmentTooLong;
        },
        error.ZixWebrtc_MediaSrtcp_Truncated => Error.ZixWebrtc_MediaPeerMedia_Truncated,
    };
}

/// Map a StreamSet error onto the same condition of this module.
fn streamSetError(err: stream_set.StreamSet.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_MediaStreamSet_TooManyStreams => {
            return Error.ZixWebrtc_MediaPeerMedia_TooManyStreams;
        },
        error.ZixWebrtc_MediaStreamSet_UnsupportedProfile => {
            return Error.ZixWebrtc_MediaPeerMedia_UnsupportedProfile;
        },
    };
}

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// The incoming tag does not match, so the packet is not from the peer that holds the key.
    ZixWebrtc_MediaPeerMedia_AuthenticationFailed,
    /// Every index this key may use has been used. The association has to be re-keyed.
    ZixWebrtc_MediaPeerMedia_IndexExhausted,
    /// No room in the buffer for the outgoing tag.
    ZixWebrtc_MediaPeerMedia_NoSpace,
    /// An index already accepted on the way in, or too old to tell apart from one.
    ZixWebrtc_MediaPeerMedia_Replayed,
    /// A payload past what one counter block may cover.
    ZixWebrtc_MediaPeerMedia_SegmentTooLong,
    /// This receiver already carries MAX_ROUTES sources.
    ZixWebrtc_MediaPeerMedia_TooManyRoutes,
    /// This direction already holds MAX_STREAMS identifiers.
    ZixWebrtc_MediaPeerMedia_TooManyStreams,
    /// Shorter than the two identifiers need, or the block does not divide evenly.
    ZixWebrtc_MediaPeerMedia_Truncated,
    /// A profile with no keys to run on.
    ZixWebrtc_MediaPeerMedia_UnsupportedProfile,
    /// An RTP version other than 2.
    ZixWebrtc_MediaPeerMedia_UnsupportedVersion,
};

/// Build one peer's media from what its handshake exported.
///
/// Param:
/// negotiated - exporter.SrtpProfile (the profile use_srtp agreed on)
/// keys - exporter.SrtpKeys (the four values RFC 5764 4.2 splits out)
///
/// Return:
/// - PeerMedia with no stream open yet
/// - Error.ZixWebrtc_MediaPeerMedia_UnsupportedProfile
pub fn init(negotiated: exporter.SrtpProfile, keys: exporter.SrtpKeys) Error!Self {
    return .{
        .negotiated = negotiated,
        .inbound = stream_set.StreamSet.init(
            negotiated,
            keys.client_write_key,
            keys.client_write_salt,
        ) catch |err| return streamSetError(err),
        .outbound = stream_set.StreamSet.init(
            negotiated,
            keys.server_write_key,
            keys.server_write_salt,
        ) catch |err| return streamSetError(err),
        .control_in = srtcp.Session.init(
            negotiated,
            keys.client_write_key,
            keys.client_write_salt,
        ) catch |err| return sessionInitError(err),
        .control_out = srtcp.Session.init(
            negotiated,
            keys.server_write_key,
            keys.server_write_salt,
        ) catch |err| return sessionInitError(err),
        .routes = .{},
    };
}

/// Open one media packet this peer sent.
///
/// Note:
/// - Works in place. The identifier is read from the header, which SRTP leaves in the clear,
///   so the right stream is picked before anything is decrypted.
///
/// Param:
/// buffer - []u8 (holds the protected packet at its start, rewritten in place)
/// packet_len - usize (how much of it is the packet)
///
/// Return:
/// - Opened, borrowing `buffer`
/// - Error.ZixWebrtc_MediaPeerMedia_Truncated,
///   Error.ZixWebrtc_MediaPeerMedia_UnsupportedVersion, Error.ZixWebrtc_MediaPeerMedia_Replayed,
///   Error.ZixWebrtc_MediaPeerMedia_AuthenticationFailed,
///   Error.ZixWebrtc_MediaPeerMedia_SegmentTooLong,
///   Error.ZixWebrtc_MediaPeerMedia_TooManyStreams,
///   Error.ZixWebrtc_MediaPeerMedia_UnsupportedProfile
pub fn open(self: *Self, buffer: []u8, packet_len: usize) Error!Opened {
    if (packet_len > buffer.len) return Error.ZixWebrtc_MediaPeerMedia_Truncated;

    const header = (rtp.read(buffer[0..packet_len]) catch |err| return rtpError(err)).header;
    const stream = self.inbound.sessionFor(header.ssrc) catch |err| return streamSetError(err);

    return .{
        .header = header,
        .plain = forward.open(stream, buffer, packet_len) catch |err| return forwardError(err),
    };
}

/// Seal one opened packet for this peer, on the route its source feeds.
///
/// Note:
/// - `buffer` holds the plain packet at its start and needs `overhead()` bytes spare behind it.
/// - The route is admitted here on a source's first packet, so a receiver needs nothing said
///   about a sender before that sender speaks.
///
/// Param:
/// header - rtp.Header (the source's own header, from `open`)
/// buffer - []u8 (holds the plain packet at its start, rewritten in place)
/// body_len - usize (how much of it is the plain packet)
///
/// Return:
/// - []const u8, the datagram to send to this peer, borrowing `buffer`
/// - Error.ZixWebrtc_MediaPeerMedia_Truncated,
///   Error.ZixWebrtc_MediaPeerMedia_UnsupportedVersion, Error.ZixWebrtc_MediaPeerMedia_NoSpace,
///   Error.ZixWebrtc_MediaPeerMedia_SegmentTooLong,
///   Error.ZixWebrtc_MediaPeerMedia_TooManyStreams,
///   Error.ZixWebrtc_MediaPeerMedia_TooManyRoutes,
///   Error.ZixWebrtc_MediaPeerMedia_UnsupportedProfile
pub fn sealFor(
    self: *Self,
    header: rtp.Header,
    buffer: []u8,
    body_len: usize,
) Error![]const u8 {
    const carried = self.routes.admit(header.ssrc) catch |err| return tableError(err);
    const stream = self.outbound.sessionFor(
        carried.mapping.ssrc,
    ) catch |err| return streamSetError(err);

    const packet = forward.reseal(
        stream,
        carried.mapping,
        buffer,
        body_len,
    ) catch |err| return forwardError(err);

    carried.sent(header);

    return packet;
}

/// Open one control packet this peer sent.
///
/// Note:
/// - A forwarder never passes a control packet along. Reports name streams by the numbers they
///   had before the rewrite, so relaying one tells the far side about a stream it has never
///   seen. What arrives here is read and answered, and that is all.
///
/// Param:
/// buffer - []u8 (holds the protected compound packet at its start, rewritten in place)
/// packet_len - usize (how much of it is the packet)
///
/// Return:
/// - []const u8, the plain compound packet, borrowing `buffer`
/// - Error.ZixWebrtc_MediaPeerMedia_Truncated, Error.ZixWebrtc_MediaPeerMedia_Replayed,
///   Error.ZixWebrtc_MediaPeerMedia_AuthenticationFailed,
///   Error.ZixWebrtc_MediaPeerMedia_SegmentTooLong
pub fn openControl(self: *Self, buffer: []u8, packet_len: usize) Error![]const u8 {
    if (packet_len > buffer.len) return Error.ZixWebrtc_MediaPeerMedia_Truncated;

    return self.control_in.unprotect(buffer[0..packet_len]) catch |err| sessionOpenError(err);
}

/// Seal one control packet for this peer.
///
/// Param:
/// buffer - []u8 (holds the plain compound packet at its start, rewritten in place)
/// body_len - usize (how much of it is the plain packet)
///
/// Return:
/// - []const u8, the datagram to send to this peer, borrowing `buffer`
/// - Error.ZixWebrtc_MediaPeerMedia_Truncated, Error.ZixWebrtc_MediaPeerMedia_NoSpace,
///   Error.ZixWebrtc_MediaPeerMedia_SegmentTooLong,
///   Error.ZixWebrtc_MediaPeerMedia_IndexExhausted
pub fn sealControl(self: *Self, buffer: []u8, body_len: usize) Error![]const u8 {
    return self.control_out.protect(buffer, body_len) catch |err| sessionProtectError(err);
}

/// How many bytes sealing adds to a packet going to this peer.
///
/// Return:
/// - usize
pub fn overhead(self: Self) usize {
    return self.outbound.overhead();
}

/// How many bytes sealing adds to a control packet going to this peer.
///
/// Return:
/// - usize
pub fn controlOverhead(self: Self) usize {
    return self.control_out.overhead();
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const TEST_KEYS: exporter.SrtpKeys = .{
    .client_write_key = @splat(0x11),
    .server_write_key = @splat(0x22),
    .client_write_salt = @splat(0x33),
    .server_write_salt = @splat(0x44),
};

const OTHER_KEYS: exporter.SrtpKeys = .{
    .client_write_key = @splat(0x55),
    .server_write_key = @splat(0x66),
    .client_write_salt = @splat(0x77),
    .server_write_salt = @splat(0x88),
};

const PROFILE: exporter.SrtpProfile = .SRTP_AES128_CM_HMAC_SHA1_80;

/// The browser half of one peer: it writes with the client key and reads with the server key,
/// which is the mirror of what PeerMedia holds.
const Browser = struct {
    sending: stream_set.StreamSet,
    receiving: stream_set.StreamSet,
    control_sending: srtcp.Session,
    control_receiving: srtcp.Session,

    fn init(keys: exporter.SrtpKeys) !Browser {
        return .{
            .sending = try stream_set.StreamSet.init(
                PROFILE,
                keys.client_write_key,
                keys.client_write_salt,
            ),
            .receiving = try stream_set.StreamSet.init(
                PROFILE,
                keys.server_write_key,
                keys.server_write_salt,
            ),
            .control_sending = try srtcp.Session.init(
                PROFILE,
                keys.client_write_key,
                keys.client_write_salt,
            ),
            .control_receiving = try srtcp.Session.init(
                PROFILE,
                keys.server_write_key,
                keys.server_write_salt,
            ),
        };
    }

    /// One protected packet, as this browser would send it.
    fn send(
        self: *Browser,
        buffer: []u8,
        ssrc: u32,
        sequence: u16,
        payload: []const u8,
    ) ![]const u8 {
        const written = try rtp.write(buffer, .{
            .payload_type = 96,
            .sequence = sequence,
            .timestamp = 90 * @as(u32, sequence),
            .ssrc = ssrc,
        }, payload);

        return (try self.sending.sessionFor(ssrc)).protect(buffer, written.len);
    }

    /// One packet opened, as this browser would receive it.
    fn receive(self: *Browser, buffer: []u8, packet_len: usize) !rtp.Packet {
        const ssrc = (try rtp.read(buffer[0..packet_len])).header.ssrc;

        return rtp.read(
            try (try self.receiving.sessionFor(ssrc)).unprotect(buffer[0..packet_len]),
        );
    }

    /// One keyframe request, as this browser would send it.
    fn askForKeyframe(self: *Browser, buffer: []u8, own_ssrc: u32, media_ssrc: u32) ![]const u8 {
        const written = try feedback.writePictureLoss(buffer, own_ssrc, media_ssrc);

        return self.control_sending.protect(buffer, written.len);
    }

    /// One control packet opened, as this browser would receive it.
    fn receiveControl(self: *Browser, buffer: []u8, packet_len: usize) ![]const u8 {
        return self.control_receiving.unprotect(buffer[0..packet_len]);
    }
};

test "zix webrtc media: peer media init, a profile with no cipher is refused" {
    try std.testing.expectError(
        error.ZixWebrtc_MediaPeerMedia_UnsupportedProfile,
        Self.init(.SRTP_NULL_HMAC_SHA1_32, TEST_KEYS),
    );
}

test "zix webrtc media: peer media open, what the peer sent comes back with its own header" {
    var sender = try Browser.init(TEST_KEYS);
    var media = try Self.init(PROFILE, TEST_KEYS);

    var buffer: [256]u8 = undefined;
    const protected = try sender.send(&buffer, 0x1111_1111, 100, "camera bytes");

    const opened = try media.open(&buffer, protected.len);

    try std.testing.expectEqual(@as(u32, 0x1111_1111), opened.header.ssrc);
    try std.testing.expectEqual(@as(u16, 100), opened.header.sequence);
    try std.testing.expectEqualStrings("camera bytes", (try rtp.read(opened.plain)).payload);
}

test "zix webrtc media: peer media open, a packet keyed the other way is refused" {
    // The direction trap: a peer that sealed with the server key is not this peer sending.
    var stranger = try Browser.init(OTHER_KEYS);
    var media = try Self.init(PROFILE, TEST_KEYS);

    var buffer: [256]u8 = undefined;
    const protected = try stranger.send(&buffer, 0x1111_1111, 1, "not from here");

    try std.testing.expectError(
        error.ZixWebrtc_MediaPeerMedia_AuthenticationFailed,
        media.open(&buffer, protected.len),
    );
}

test "zix webrtc media: peer media, one packet crosses a forwarder to a peer keyed differently" {
    var sender = try Browser.init(TEST_KEYS);
    var receiver = try Browser.init(OTHER_KEYS);

    var sender_media = try Self.init(PROFILE, TEST_KEYS);
    var receiver_media = try Self.init(PROFILE, OTHER_KEYS);

    var buffer: [256]u8 = undefined;
    const protected = try sender.send(&buffer, 0x1111_1111, 100, "across the room");
    const opened = try sender_media.open(&buffer, protected.len);

    var outgoing: [256]u8 = undefined;
    @memcpy(outgoing[0..opened.plain.len], opened.plain);

    const sealed = try receiver_media.sealFor(opened.header, &outgoing, opened.plain.len);

    var received: [256]u8 = undefined;
    @memcpy(received[0..sealed.len], sealed);

    const arrived = try receiver.receive(&received, sealed.len);

    // The source's own identifier and numbering, since nothing has been renumbered, and the
    // payload the sender put in.
    try std.testing.expectEqual(@as(u32, 0x1111_1111), arrived.header.ssrc);
    try std.testing.expectEqual(@as(u16, 100), arrived.header.sequence);
    try std.testing.expectEqualStrings("across the room", arrived.payload);
}

test "zix webrtc media: peer media sealFor, a room takes one opened packet" {
    var sender = try Browser.init(TEST_KEYS);
    var first = try Browser.init(OTHER_KEYS);

    const THIRD_KEYS: exporter.SrtpKeys = .{
        .client_write_key = @splat(0x99),
        .server_write_key = @splat(0xAA),
        .client_write_salt = @splat(0xBB),
        .server_write_salt = @splat(0xCC),
    };

    var second = try Browser.init(THIRD_KEYS);

    var sender_media = try Self.init(PROFILE, TEST_KEYS);
    var first_media = try Self.init(PROFILE, OTHER_KEYS);
    var second_media = try Self.init(PROFILE, THIRD_KEYS);

    var buffer: [256]u8 = undefined;
    const protected = try sender.send(&buffer, 0x1111_1111, 7, "one to everybody");
    const opened = try sender_media.open(&buffer, protected.len);

    var plain: [256]u8 = undefined;
    @memcpy(plain[0..opened.plain.len], opened.plain);
    const body_len = opened.plain.len;

    var first_out: [256]u8 = undefined;
    @memcpy(first_out[0..body_len], plain[0..body_len]);
    const for_first = try first_media.sealFor(opened.header, &first_out, body_len);
    const first_len = for_first.len;

    var second_out: [256]u8 = undefined;
    @memcpy(second_out[0..body_len], plain[0..body_len]);
    const for_second = try second_media.sealFor(opened.header, &second_out, body_len);
    const second_len = for_second.len;

    try std.testing.expect(!std.mem.eql(u8, first_out[0..first_len], second_out[0..second_len]));

    try std.testing.expectEqualStrings(
        "one to everybody",
        (try first.receive(&first_out, first_len)).payload,
    );
    try std.testing.expectEqualStrings(
        "one to everybody",
        (try second.receive(&second_out, second_len)).payload,
    );
}

test "zix webrtc media: peer media sealFor, a stream of packets keeps its order" {
    var sender = try Browser.init(TEST_KEYS);
    var receiver = try Browser.init(OTHER_KEYS);

    var sender_media = try Self.init(PROFILE, TEST_KEYS);
    var receiver_media = try Self.init(PROFILE, OTHER_KEYS);

    for (0..8) |step| {
        const sequence: u16 = @intCast(200 + step);

        var buffer: [256]u8 = undefined;
        const protected = try sender.send(&buffer, 0x1111_1111, sequence, "frame");
        const opened = try sender_media.open(&buffer, protected.len);

        var outgoing: [256]u8 = undefined;
        @memcpy(outgoing[0..opened.plain.len], opened.plain);

        const sealed = try receiver_media.sealFor(opened.header, &outgoing, opened.plain.len);
        const sealed_len = sealed.len;

        const arrived = try receiver.receive(&outgoing, sealed_len);

        try std.testing.expectEqual(sequence, arrived.header.sequence);
        try std.testing.expectEqualStrings("frame", arrived.payload);
    }

    // One route, one stream each way, and the last numbers it sent are the last it was given.
    try std.testing.expectEqual(@as(usize, 1), receiver_media.routes.live);
    try std.testing.expectEqual(
        @as(u16, 207),
        receiver_media.routes.find(0x1111_1111).?.last_sequence,
    );
}

test "zix webrtc media: peer media sealFor, audio and video keep their own streams" {
    var sender = try Browser.init(TEST_KEYS);
    var receiver = try Browser.init(OTHER_KEYS);

    var sender_media = try Self.init(PROFILE, TEST_KEYS);
    var receiver_media = try Self.init(PROFILE, OTHER_KEYS);

    const streams = [_]u32{ 0xAAAA_AAAA, 0xBBBB_BBBB };

    for (streams) |ssrc| {
        var buffer: [256]u8 = undefined;
        const protected = try sender.send(&buffer, ssrc, 100, "two of them");
        const opened = try sender_media.open(&buffer, protected.len);

        var outgoing: [256]u8 = undefined;
        @memcpy(outgoing[0..opened.plain.len], opened.plain);

        const sealed = try receiver_media.sealFor(opened.header, &outgoing, opened.plain.len);
        const sealed_len = sealed.len;

        try std.testing.expectEqual(
            ssrc,
            (try receiver.receive(&outgoing, sealed_len)).header.ssrc,
        );
    }

    try std.testing.expectEqual(@as(usize, 2), receiver_media.routes.live);
    try std.testing.expectEqual(@as(usize, 2), receiver_media.outbound.live);
    try std.testing.expectEqual(@as(usize, 2), sender_media.inbound.live);

    // Nothing was ever sealed for the sender, and nothing was ever opened from the receiver.
    try std.testing.expectEqual(@as(usize, 0), sender_media.outbound.live);
    try std.testing.expectEqual(@as(usize, 0), receiver_media.inbound.live);
}

test "zix webrtc media: peer media openControl, a keyframe request comes back readable" {
    var receiver = try Browser.init(TEST_KEYS);
    var media = try Self.init(PROFILE, TEST_KEYS);

    var buffer: [256]u8 = undefined;
    const protected = try receiver.askForKeyframe(&buffer, 0x9999_9999, 0x1111_1111);

    const compound = try media.openControl(&buffer, protected.len);
    var walk = try rtcp.begin(compound);
    const packet = walk.next().?;

    try std.testing.expectEqual(feedback.PayloadFormat.PLI, try feedback.payloadFormat(packet));
    try std.testing.expectEqual(@as(u32, 0x1111_1111), (try feedback.read(packet)).media_ssrc);
}

test "zix webrtc media: peer media sealControl, a keyframe request reaches the peer" {
    // The control path a forwarder really runs: a receiver asks, and the sender is asked in its
    // own right rather than handed the receiver's packet.
    var sender = try Browser.init(TEST_KEYS);
    var sender_media = try Self.init(PROFILE, TEST_KEYS);

    var buffer: [256]u8 = undefined;
    const written = try feedback.writePictureLoss(&buffer, 0x0000_0001, 0x1111_1111);
    const sealed = try sender_media.sealControl(&buffer, written.len);
    const sealed_len = sealed.len;

    const compound = try sender.receiveControl(&buffer, sealed_len);
    var walk = try rtcp.begin(compound);
    const packet = walk.next().?;

    try std.testing.expectEqual(feedback.PayloadFormat.PLI, try feedback.payloadFormat(packet));
    try std.testing.expectEqual(@as(u32, 0x1111_1111), (try feedback.read(packet)).media_ssrc);
}

test "zix webrtc media: peer media openControl, a packet keyed the other way is refused" {
    var stranger = try Browser.init(OTHER_KEYS);
    var media = try Self.init(PROFILE, TEST_KEYS);

    var buffer: [256]u8 = undefined;
    const protected = try stranger.askForKeyframe(&buffer, 0x9999_9999, 0x1111_1111);

    try std.testing.expectError(
        error.ZixWebrtc_MediaPeerMedia_AuthenticationFailed,
        media.openControl(&buffer, protected.len),
    );
}

test "zix webrtc media: peer media overhead, it covers what sealFor writes" {
    var sender = try Browser.init(TEST_KEYS);
    var sender_media = try Self.init(PROFILE, TEST_KEYS);
    var receiver_media = try Self.init(PROFILE, OTHER_KEYS);

    var buffer: [256]u8 = undefined;
    const protected = try sender.send(&buffer, 0x1111_1111, 1, "sizing");
    const opened = try sender_media.open(&buffer, protected.len);
    const body_len = opened.plain.len;

    var outgoing: [256]u8 = undefined;
    @memcpy(outgoing[0..body_len], opened.plain);

    const sealed = try receiver_media.sealFor(opened.header, &outgoing, body_len);

    try std.testing.expectEqual(body_len + receiver_media.overhead(), sealed.len);
}

test "zix webrtc media: peer media sealFor, a buffer with no room for the tag is refused" {
    var sender = try Browser.init(TEST_KEYS);
    var sender_media = try Self.init(PROFILE, TEST_KEYS);
    var receiver_media = try Self.init(PROFILE, OTHER_KEYS);

    var buffer: [256]u8 = undefined;
    const protected = try sender.send(&buffer, 0x1111_1111, 1, "needs room");
    const opened = try sender_media.open(&buffer, protected.len);
    const body_len = opened.plain.len;

    var tight: [256]u8 = undefined;
    @memcpy(tight[0..body_len], opened.plain);

    try std.testing.expectError(
        error.ZixWebrtc_MediaPeerMedia_NoSpace,
        receiver_media.sealFor(
            opened.header,
            tight[0 .. body_len + receiver_media.overhead() - 1],
            body_len,
        ),
    );
}

