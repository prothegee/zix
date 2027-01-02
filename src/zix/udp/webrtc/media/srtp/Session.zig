//! ZIX Webrtc media srtp Session
//!
//! ### file: src/zix/udp/webrtc/media/srtp/Session.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One direction of one stream.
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
const cipher = @import("../srtp_cipher.zig");
const exporter = @import("tlz").Dtls.exporter;
const packet_index = @import("../srtp_index.zig");
const profile = @import("../profile.zig");
const rtp = @import("../rtp.zig");
const srtp = @import("../srtp.zig");
const srtp_auth = @import("../srtp_auth.zig");
const srtp_key = @import("../srtp_key.zig");

// --------------------------------------------------------- //
// Fields:

keys: srtp_key.SessionKeys,
/// Tag length in bytes, fixed by the profile.
tag_len: usize,
/// The rollover counter, counted the same way on both sides.
index: packet_index.Estimator,
/// Indices already used. A receiver drops a repeat, and a sender never encrypts two packets
/// under one.
replay: packet_index.ReplayList,

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// Map a rtp error onto the same condition of this module.
fn rtpOpenError(err: rtp.Error) OpenError {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_MediaRtp_Truncated => OpenError.ZixWebrtc_MediaSrtp_Truncated,
        error.ZixWebrtc_MediaRtp_UnsupportedVersion => {
            return OpenError.ZixWebrtc_MediaSrtp_UnsupportedVersion;
        },
    };
}

/// Map a rtp error onto the same condition of this module.
fn rtpProtectError(err: rtp.Error) ProtectError {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_MediaRtp_Truncated => ProtectError.ZixWebrtc_MediaSrtp_Truncated,
        error.ZixWebrtc_MediaRtp_UnsupportedVersion => {
            return ProtectError.ZixWebrtc_MediaSrtp_UnsupportedVersion;
        },
    };
}

/// Map a srtp cipher error onto the same condition of this module.
fn srtpCipherOpenError(err: cipher.Error) OpenError {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_MediaSrtpCipher_SegmentTooLong => {
            return OpenError.ZixWebrtc_MediaSrtp_SegmentTooLong;
        },
    };
}

/// Map a srtp cipher error onto the same condition of this module.
fn srtpCipherProtectError(err: cipher.Error) ProtectError {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_MediaSrtpCipher_SegmentTooLong => {
            return ProtectError.ZixWebrtc_MediaSrtp_SegmentTooLong;
        },
    };
}

// --------------------------------------------------------- //
// Public:

/// What `init` can raise.
pub const InitError = error{
    /// A profile with no keys to run on.
    ZixWebrtc_MediaSrtp_UnsupportedProfile,
};

/// What `unprotect` can raise.
pub const OpenError = error{
    /// The tag does not match, so the packet is not from the peer that holds the key.
    ZixWebrtc_MediaSrtp_AuthenticationFailed,
    /// An index already accepted, or too old to tell apart from one.
    ZixWebrtc_MediaSrtp_Replayed,
    /// A payload past what one counter block may cover.
    ZixWebrtc_MediaSrtp_SegmentTooLong,
    /// Too short to hold an RTP header.
    ZixWebrtc_MediaSrtp_Truncated,
    /// An RTP version other than 2.
    ZixWebrtc_MediaSrtp_UnsupportedVersion,
};

/// What `protect` can raise.
pub const ProtectError = error{
    /// No room in the buffer for the authentication tag.
    ZixWebrtc_MediaSrtp_NoSpace,
    /// An index already used, or too old to tell apart from one.
    ZixWebrtc_MediaSrtp_Replayed,
    /// A payload past what one counter block may cover.
    ZixWebrtc_MediaSrtp_SegmentTooLong,
    /// Too short to hold an RTP header.
    ZixWebrtc_MediaSrtp_Truncated,
    /// An RTP version other than 2.
    ZixWebrtc_MediaSrtp_UnsupportedVersion,
};

pub const Error = InitError || OpenError || ProtectError;

/// Derive the session keys and open a stream.
///
/// Param:
/// negotiated - exporter.SrtpProfile (what the DTLS handshake agreed on)
/// master_key - [srtp_key.MASTER_KEY_LEN]u8 (one direction's key from the exporter)
/// master_salt - [srtp_key.MASTER_SALT_LEN]u8 (that direction's salt)
///
/// Return:
/// - Session
/// - Error.ZixWebrtc_MediaSrtp_UnsupportedProfile
pub fn init(
    negotiated: exporter.SrtpProfile,
    master_key: [srtp_key.MASTER_KEY_LEN]u8,
    master_salt: [srtp_key.MASTER_SALT_LEN]u8,
) InitError!Self {
    const parameters = profile.parametersFor(
        negotiated,
    ) catch |err| switch (err) {
        else => return InitError.ZixWebrtc_MediaSrtp_UnsupportedProfile,
    };

    return .{
        .keys = srtp_key.rtpKeys(master_key, master_salt),
        .tag_len = parameters.rtp_tag_len,
        .index = .{},
        .replay = .{},
    };
}

/// How many bytes protection adds.
///
/// Return:
/// - usize
pub fn overhead(self: Self) usize {
    return self.tag_len;
}

/// Protect a packet in place (RFC 3711 3.3).
///
/// Note:
/// - `buffer` holds the plain packet at its start and must have `overhead()` bytes spare
///   behind it for the tag.
/// - Packets may come out of order, which is what a forwarder is handed by a real network. Each
///   one is protected under its own index, and only the newest moves the counter.
///
/// Param:
/// buffer - []u8 (working buffer, rewritten in place)
/// packet_len - usize (how much of it is the plain packet)
///
/// Return:
/// - []const u8, the protected packet, longer than what went in
/// - Error.ZixWebrtc_MediaSrtp_Truncated, Error.ZixWebrtc_MediaSrtp_UnsupportedVersion,
///   Error.ZixWebrtc_MediaSrtp_NoSpace, Error.ZixWebrtc_MediaSrtp_SegmentTooLong,
///   Error.ZixWebrtc_MediaSrtp_Replayed
pub fn protect(self: *Self, buffer: []u8, packet_len: usize) ProtectError![]const u8 {
    if (packet_len > buffer.len) return ProtectError.ZixWebrtc_MediaSrtp_Truncated;
    if (buffer.len - packet_len < self.tag_len) return ProtectError.ZixWebrtc_MediaSrtp_NoSpace;

    const parsed = rtp.read(buffer[0..packet_len]) catch |err| return rtpProtectError(err);
    const index = self.index.estimate(parsed.header.sequence);

    if (self.index.isBeforeStart(index) or !self.replay.isNew(index.value())) {
        return ProtectError.ZixWebrtc_MediaSrtp_Replayed;
    }

    const block = cipher.counterBlock(self.keys.cipher_salt, parsed.header.ssrc, index.value());
    cipher.apply(
        buffer[parsed.header_len..packet_len],
        self.keys.cipher_key,
        block,
    ) catch |err| return srtpCipherProtectError(err);

    srtp_auth.tagRtp(
        buffer[packet_len..][0..self.tag_len],
        self.keys.auth_key,
        buffer[0..packet_len],
        index.roc,
    ) catch |err| switch (err) {
        // The tag length comes from the profile table, which holds only lengths the tag allows.
        error.ZixWebrtc_MediaSrtpAuth_BadTagLength => unreachable,
    };

    self.index.accept(index);
    self.replay.accept(index.value());

    return buffer[0 .. packet_len + self.tag_len];
}

/// Open a protected packet in place (RFC 3711 3.3).
///
/// Param:
/// packet - []u8 (one received packet, tag included, rewritten in place)
///
/// Return:
/// - []const u8, the plain packet, shorter than what came in
/// - Error.ZixWebrtc_MediaSrtp_Truncated, Error.ZixWebrtc_MediaSrtp_UnsupportedVersion,
///   Error.ZixWebrtc_MediaSrtp_Replayed, Error.ZixWebrtc_MediaSrtp_AuthenticationFailed,
///   Error.ZixWebrtc_MediaSrtp_SegmentTooLong
pub fn unprotect(self: *Self, packet: []u8) OpenError![]const u8 {
    if (packet.len < rtp.FIXED_HEADER_LEN +
        self.tag_len) return OpenError.ZixWebrtc_MediaSrtp_Truncated;

    const body_len = packet.len - self.tag_len;
    const parsed = rtp.read(packet[0..body_len]) catch |err| return rtpOpenError(err);
    const index = self.index.estimate(parsed.header.sequence);

    if (!self.replay.isNew(index.value())) return OpenError.ZixWebrtc_MediaSrtp_Replayed;

    srtp_auth.verifyRtp(
        packet[body_len..],
        self.keys.auth_key,
        packet[0..body_len],
        index.roc,
    ) catch |failure| return switch (failure) {
        error.ZixWebrtc_MediaSrtpAuth_AuthenticationFailed => {
            return OpenError.ZixWebrtc_MediaSrtp_AuthenticationFailed;
        },
        error.ZixWebrtc_MediaSrtpAuth_BadTagLength => unreachable,
    };

    const block = cipher.counterBlock(self.keys.cipher_salt, parsed.header.ssrc, index.value());
    cipher.apply(
        packet[parsed.header_len..body_len],
        self.keys.cipher_key,
        block,
    ) catch |err| return srtpCipherOpenError(err);

    self.index.accept(index);
    self.replay.accept(index.value());

    return packet[0..body_len];
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const TEST_MASTER_KEY: [srtp_key.MASTER_KEY_LEN]u8 = .{
    0xE1, 0xF9, 0x7A, 0x0D, 0x3E, 0x01, 0x8B, 0xE0,
    0xD6, 0x4F, 0xA3, 0x2C, 0x06, 0xDE, 0x41, 0x39,
};

const TEST_MASTER_SALT: [srtp_key.MASTER_SALT_LEN]u8 = .{
    0x0E, 0xC6, 0x75, 0xAD, 0x49, 0x8A, 0xFE,
    0xEB, 0xB6, 0x96, 0x0B, 0x3A, 0xAB, 0xE6,
};

/// A sender and a receiver keyed alike, which is what one direction of a call looks like.
const Pair = struct {
    sender: Self,
    receiver: Self,

    fn open() !Pair {
        return .{
            .sender = try Self.init(
                .SRTP_AES128_CM_HMAC_SHA1_80,
                TEST_MASTER_KEY,
                TEST_MASTER_SALT,
            ),
            .receiver = try Self.init(
                .SRTP_AES128_CM_HMAC_SHA1_80,
                TEST_MASTER_KEY,
                TEST_MASTER_SALT,
            ),
        };
    }
};

/// Build one plain RTP packet into `buffer` and return how long it is.
fn plainPacket(buffer: []u8, sequence: u16, payload: []const u8) !usize {
    const written = try rtp.write(buffer, .{
        .payload_type = 96,
        .sequence = sequence,
        .timestamp = 0x11223344,
        .ssrc = 0xDEADBEEF,
    }, payload);

    return written.len;
}

test "zix webrtc media: srtp protect, a packet opens back to what went in" {
    var pair = try Pair.open();
    var buffer: [64]u8 = undefined;

    const payload = "media bytes, no codec involved";
    const packet_len = try plainPacket(&buffer, 1, payload);
    const original: [64]u8 = buffer;

    const protected = try pair.sender.protect(&buffer, packet_len);

    try std.testing.expectEqual(packet_len + 10, protected.len);

    var received: [64]u8 = undefined;
    @memcpy(received[0..protected.len], protected);

    const opened = try pair.receiver.unprotect(received[0..protected.len]);

    try std.testing.expectEqualSlices(u8, original[0..packet_len], opened);
    try std.testing.expectEqualSlices(u8, payload, (try rtp.read(opened)).payload);
}

test "zix webrtc media: srtp protect, the header stays in the clear and the payload does not" {
    var pair = try Pair.open();
    var buffer: [64]u8 = undefined;

    const payload = "encrypted from here on";
    const packet_len = try plainPacket(&buffer, 7, payload);
    const header: [rtp.FIXED_HEADER_LEN]u8 = buffer[0..rtp.FIXED_HEADER_LEN].*;

    const protected = try pair.sender.protect(&buffer, packet_len);

    // A forwarder reads the sequence number and the SSRC without any key at all.
    try std.testing.expectEqualSlices(u8, &header, protected[0..rtp.FIXED_HEADER_LEN]);
    try std.testing.expectEqual(@as(u16, 7), (try rtp.read(protected)).header.sequence);

    // And the payload is not the bytes that went in.
    try std.testing.expect(
        !std.mem.eql(u8, payload, protected[rtp.FIXED_HEADER_LEN..packet_len]),
    );
}

test "zix webrtc media: srtp unprotect, a tampered payload is refused" {
    var pair = try Pair.open();
    var buffer: [64]u8 = undefined;

    const packet_len = try plainPacket(&buffer, 1, "the bytes under the tag");
    const protected = try pair.sender.protect(&buffer, packet_len);

    var received: [64]u8 = undefined;
    @memcpy(received[0..protected.len], protected);
    received[rtp.FIXED_HEADER_LEN] ^= 0x01;

    try std.testing.expectError(
        error.ZixWebrtc_MediaSrtp_AuthenticationFailed,
        pair.receiver.unprotect(received[0..protected.len]),
    );
}

test "zix webrtc media: srtp unprotect, a tampered header is refused" {
    var pair = try Pair.open();
    var buffer: [64]u8 = undefined;

    const packet_len = try plainPacket(&buffer, 1, "header is authenticated too");
    const protected = try pair.sender.protect(&buffer, packet_len);

    var received: [64]u8 = undefined;
    @memcpy(received[0..protected.len], protected);

    // The header is readable, which does not make it changeable.
    try rtp.setSsrc(received[0..protected.len], 0x0BADF00D);

    try std.testing.expectError(
        error.ZixWebrtc_MediaSrtp_AuthenticationFailed,
        pair.receiver.unprotect(received[0..protected.len]),
    );
}

test "zix webrtc media: srtp unprotect, a packet from the wrong key is refused" {
    var pair = try Pair.open();
    var other_salt = TEST_MASTER_SALT;
    other_salt[0] ^= 0x01;

    var stranger = try Self.init(.SRTP_AES128_CM_HMAC_SHA1_80, TEST_MASTER_KEY, other_salt);

    var buffer: [64]u8 = undefined;
    const packet_len = try plainPacket(&buffer, 1, "keyed differently");
    const protected = try stranger.protect(&buffer, packet_len);

    var received: [64]u8 = undefined;
    @memcpy(received[0..protected.len], protected);

    try std.testing.expectError(
        error.ZixWebrtc_MediaSrtp_AuthenticationFailed,
        pair.receiver.unprotect(received[0..protected.len]),
    );
}

test "zix webrtc media: srtp unprotect, the same packet twice is refused" {
    var pair = try Pair.open();
    var buffer: [64]u8 = undefined;

    const packet_len = try plainPacket(&buffer, 1, "replay me");
    const protected = try pair.sender.protect(&buffer, packet_len);

    var first: [64]u8 = undefined;
    var second: [64]u8 = undefined;
    @memcpy(first[0..protected.len], protected);
    @memcpy(second[0..protected.len], protected);

    _ = try pair.receiver.unprotect(first[0..protected.len]);

    try std.testing.expectError(
        error.ZixWebrtc_MediaSrtp_Replayed,
        pair.receiver.unprotect(second[0..protected.len]),
    );
}

test "zix webrtc media: srtp unprotect, a forged packet leaves the counter alone" {
    // The ordering this file is built around: a packet that fails the tag must not move the
    // rollover counter, or the genuine stream behind it stops opening.
    var pair = try Pair.open();
    var buffer: [64]u8 = undefined;

    const first_len = try plainPacket(&buffer, 1, "genuine");
    const first = try pair.sender.protect(&buffer, first_len);

    var received: [64]u8 = undefined;
    @memcpy(received[0..first.len], first);
    _ = try pair.receiver.unprotect(received[0..first.len]);

    // A forgery claiming a sequence number far ahead, which would wrap the counter if accepted.
    var forged: [64]u8 = undefined;
    const forged_len = try plainPacket(&forged, 40000, "forged");
    @memset(forged[forged_len..][0..10], 0xFF);

    try std.testing.expectError(
        error.ZixWebrtc_MediaSrtp_AuthenticationFailed,
        pair.receiver.unprotect(forged[0 .. forged_len + 10]),
    );

    // The next genuine packet still opens.
    var next_buffer: [64]u8 = undefined;
    const next_len = try plainPacket(&next_buffer, 2, "still genuine");
    const next = try pair.sender.protect(&next_buffer, next_len);

    @memcpy(received[0..next.len], next);
    const opened = try pair.receiver.unprotect(received[0..next.len]);

    try std.testing.expectEqualStrings("still genuine", (try rtp.read(opened)).payload);
}

test "zix webrtc media: srtp, a stream that wraps its sequence number keeps opening" {
    var pair = try Pair.open();

    // The rollover counter is not on the wire, so both sides have to reach the same one on their
    // own. This is the case that proves they do.
    const sequences = [_]u16{ 65533, 65534, 65535, 0, 1, 2 };

    for (sequences) |sequence| {
        var buffer: [64]u8 = undefined;
        const packet_len = try plainPacket(&buffer, sequence, "across the wrap");
        const protected = try pair.sender.protect(&buffer, packet_len);

        var received: [64]u8 = undefined;
        @memcpy(received[0..protected.len], protected);

        const opened = try pair.receiver.unprotect(received[0..protected.len]);
        try std.testing.expectEqualStrings("across the wrap", (try rtp.read(opened)).payload);
    }

    try std.testing.expectEqual(@as(u32, 1), pair.sender.index.roc);
    try std.testing.expectEqual(@as(u32, 1), pair.receiver.index.roc);
}

test "zix webrtc media: srtp, two packets never share keystream" {
    var pair = try Pair.open();

    var first: [64]u8 = undefined;
    var second: [64]u8 = undefined;

    const payload = "identical payload bytes";
    const first_len = try plainPacket(&first, 1, payload);
    const second_len = try plainPacket(&second, 2, payload);

    const first_protected = try pair.sender.protect(&first, first_len);
    const second_protected = try pair.sender.protect(&second, second_len);

    // Same payload, different index, so the ciphertext must differ. Two packets that encrypted
    // alike would hand an attacker the exclusive-or of the plaintexts.
    try std.testing.expect(!std.mem.eql(
        u8,
        first_protected[rtp.FIXED_HEADER_LEN..first_len],
        second_protected[rtp.FIXED_HEADER_LEN..second_len],
    ));
}

test "zix webrtc media: srtp, the short tag profile writes four bytes and still opens" {
    var sender = try Self.init(.SRTP_AES128_CM_HMAC_SHA1_32, TEST_MASTER_KEY, TEST_MASTER_SALT);
    var receiver = try Self.init(
        .SRTP_AES128_CM_HMAC_SHA1_32,
        TEST_MASTER_KEY,
        TEST_MASTER_SALT,
    );

    try std.testing.expectEqual(@as(usize, 4), sender.overhead());

    var buffer: [64]u8 = undefined;
    const packet_len = try plainPacket(&buffer, 1, "four byte tag");
    const protected = try sender.protect(&buffer, packet_len);

    try std.testing.expectEqual(packet_len + 4, protected.len);

    var received: [64]u8 = undefined;
    @memcpy(received[0..protected.len], protected);

    try std.testing.expectEqualStrings(
        "four byte tag",
        (try rtp.read(try receiver.unprotect(received[0..protected.len]))).payload,
    );
}

test "zix webrtc media: srtp, the two profiles cannot open each other's packets" {
    var sender = try Self.init(.SRTP_AES128_CM_HMAC_SHA1_80, TEST_MASTER_KEY, TEST_MASTER_SALT);
    var receiver = try Self.init(
        .SRTP_AES128_CM_HMAC_SHA1_32,
        TEST_MASTER_KEY,
        TEST_MASTER_SALT,
    );

    var buffer: [64]u8 = undefined;
    const packet_len = try plainPacket(&buffer, 1, "tag length disagreement");
    const protected = try sender.protect(&buffer, packet_len);

    var received: [64]u8 = undefined;
    @memcpy(received[0..protected.len], protected);

    // The receiver takes the last four bytes as the tag and the rest as the packet, so nothing
    // lines up. This is what a mismatched negotiation looks like on the wire.
    try std.testing.expectError(
        error.ZixWebrtc_MediaSrtp_AuthenticationFailed,
        receiver.unprotect(received[0..protected.len]),
    );
}

test "zix webrtc media: srtp init, a profile with no keys is refused" {
    try std.testing.expectError(
        error.ZixWebrtc_MediaSrtp_UnsupportedProfile,
        Self.init(.SRTP_NULL_HMAC_SHA1_80, TEST_MASTER_KEY, TEST_MASTER_SALT),
    );
}

test "zix webrtc media: srtp protect, a buffer with no room for the tag is refused" {
    var pair = try Pair.open();
    var buffer: [24]u8 = undefined;

    const packet_len = try plainPacket(&buffer, 1, "twelve bytes");

    try std.testing.expectEqual(@as(usize, 24), packet_len);
    try std.testing.expectError(
        error.ZixWebrtc_MediaSrtp_NoSpace,
        pair.sender.protect(&buffer, packet_len),
    );
    try std.testing.expectError(
        error.ZixWebrtc_MediaSrtp_Truncated,
        pair.sender.protect(&buffer, buffer.len + 1),
    );
}

test "zix webrtc media: srtp unprotect, a packet too short is refused" {
    var pair = try Pair.open();
    var packet: [20]u8 = @splat(0);
    packet[0] = 0x80;

    try std.testing.expectError(
        error.ZixWebrtc_MediaSrtp_Truncated,
        pair.receiver.unprotect(&packet),
    );
    try std.testing.expectError(
        error.ZixWebrtc_MediaSrtp_Truncated,
        pair.receiver.unprotect(packet[0..4]),
    );
}

test "zix webrtc media: srtp unprotect, a packet that is not rtp is refused" {
    var pair = try Pair.open();
    var packet: [32]u8 = @splat(0);

    // Version 1, which no RTP packet carries.
    packet[0] = 0x40;

    try std.testing.expectError(
        error.ZixWebrtc_MediaSrtp_UnsupportedVersion,
        pair.receiver.unprotect(&packet),
    );
}

test "zix webrtc media: srtp, a packet with a csrc list encrypts from the right place" {
    var pair = try Pair.open();

    var buffer: [64]u8 = @splat(0);
    const payload = [_]u8{ 0xAA, 0xBB, 0xCC, 0xDD };

    // Two contributing sources, so the header runs to 20 bytes and not 12.
    buffer[0] = 0x82;
    buffer[1] = 96;
    std.mem.writeInt(u16, buffer[2..4], 3, .big);
    std.mem.writeInt(u32, buffer[8..12], 0xDEADBEEF, .big);
    std.mem.writeInt(u32, buffer[12..16], 0x01020304, .big);
    std.mem.writeInt(u32, buffer[16..20], 0x05060708, .big);
    @memcpy(buffer[20..24], &payload);

    const csrc: [8]u8 = buffer[12..20].*;
    const protected = try pair.sender.protect(&buffer, 24);

    // The contributing sources are header, so they stay readable.
    try std.testing.expectEqualSlices(u8, &csrc, protected[12..20]);
    try std.testing.expect(!std.mem.eql(u8, &payload, protected[20..24]));

    var received: [64]u8 = undefined;
    @memcpy(received[0..protected.len], protected);

    const opened = try pair.receiver.unprotect(received[0..protected.len]);
    try std.testing.expectEqualSlices(u8, &payload, (try rtp.read(opened)).payload);
}

test "zix webrtc media: srtp, a header-only packet protects and opens" {
    var pair = try Pair.open();
    var buffer: [32]u8 = undefined;

    const packet_len = try plainPacket(&buffer, 1, &.{});
    const protected = try pair.sender.protect(&buffer, packet_len);

    try std.testing.expectEqual(@as(usize, rtp.FIXED_HEADER_LEN + 10), protected.len);

    var received: [32]u8 = undefined;
    @memcpy(received[0..protected.len], protected);

    const opened = try pair.receiver.unprotect(received[0..protected.len]);
    try std.testing.expectEqual(@as(usize, 0), (try rtp.read(opened)).payload.len);
}

test "zix webrtc media: srtp protect, a late packet keeps the packets after it readable" {
    var pair = try Pair.open();

    // 3 is handed over before 2, the way a network reorders a burst of video.
    for ([_]u16{ 1, 3, 2, 4, 5 }) |sequence| {
        var buffer: [64]u8 = undefined;
        const packet_len = try plainPacket(&buffer, sequence, "frame");
        const protected = try pair.sender.protect(&buffer, packet_len);

        const opened = try pair.receiver.unprotect(buffer[0..protected.len]);
        try std.testing.expectEqual(sequence, (try rtp.read(opened)).header.sequence);
    }

    try std.testing.expectEqual(@as(u32, 0), pair.sender.index.roc);
}

test "zix webrtc media: srtp protect, a late packet from before a wrap opens" {
    var pair = try Pair.open();

    for ([_]u16{ 65534, 0, 65535, 1 }) |sequence| {
        var buffer: [64]u8 = undefined;
        const packet_len = try plainPacket(&buffer, sequence, "frame");
        const protected = try pair.sender.protect(&buffer, packet_len);

        _ = try pair.receiver.unprotect(buffer[0..protected.len]);
    }

    try std.testing.expectEqual(@as(u32, 1), pair.sender.index.roc);
}

test "zix webrtc media: srtp protect, one index never encrypts two packets" {
    var pair = try Pair.open();

    var first: [64]u8 = undefined;
    var second: [64]u8 = undefined;
    _ = try pair.sender.protect(&first, try plainPacket(&first, 9, "one"));

    try std.testing.expectError(
        error.ZixWebrtc_MediaSrtp_Replayed,
        pair.sender.protect(&second, try plainPacket(&second, 9, "two")),
    );
}

test "zix webrtc media: srtp protect, a packet from before the first one is refused" {
    var pair = try Pair.open();

    var buffer: [64]u8 = undefined;
    _ = try pair.sender.protect(&buffer, try plainPacket(&buffer, 5, "frame"));

    try std.testing.expectError(
        error.ZixWebrtc_MediaSrtp_Replayed,
        pair.sender.protect(&buffer, try plainPacket(&buffer, 65534, "frame")),
    );

    _ = try pair.sender.protect(&buffer, try plainPacket(&buffer, 6, "frame"));
}

test "zix webrtc media: srtp unprotect, an out-of-order packet still opens" {
    var pair = try Pair.open();

    var packets: [3][64]u8 = undefined;
    var lengths: [3]usize = undefined;

    for (0..3) |index| {
        const packet_len = try plainPacket(&packets[index], @intCast(10 + index), "reordered");
        const protected = try pair.sender.protect(&packets[index], packet_len);
        lengths[index] = protected.len;
    }

    // Delivered 2, 0, 1, which is ordinary on a lossy path.
    _ = try pair.receiver.unprotect(packets[2][0..lengths[2]]);
    _ = try pair.receiver.unprotect(packets[0][0..lengths[0]]);
    _ = try pair.receiver.unprotect(packets[1][0..lengths[1]]);

    try std.testing.expectEqual(@as(u16, 12), pair.receiver.index.highest_sequence);
}

