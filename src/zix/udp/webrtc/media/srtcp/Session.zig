//! ZIX Webrtc media srtcp Session
//!
//! ### file: src/zix/udp/webrtc/media/srtcp/Session.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One direction of the control path.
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
const report = @import("../report.zig");
const rtcp = @import("../rtcp.zig");
const srtcp = @import("../srtcp.zig");
const srtp_auth = @import("../srtp_auth.zig");
const srtp_key = @import("../srtp_key.zig");

// --------------------------------------------------------- //
// Fields:

keys: srtp_key.SessionKeys,
/// Tag length in bytes, which is the RTCP one and not always the RTP one.
tag_len: usize,
/// The index the next sent packet will carry.
send_index: u32,
replay: packet_index.ReplayList,

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// Map a srtp cipher error onto the same condition of this module.
fn srtpCipherOpenError(err: cipher.Error) OpenError {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_MediaSrtpCipher_SegmentTooLong => {
            return OpenError.ZixWebrtc_MediaSrtcp_SegmentTooLong;
        },
    };
}

/// Map a srtp cipher error onto the same condition of this module.
fn srtpCipherProtectError(err: cipher.Error) ProtectError {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_MediaSrtpCipher_SegmentTooLong => {
            return ProtectError.ZixWebrtc_MediaSrtcp_SegmentTooLong;
        },
    };
}

// --------------------------------------------------------- //
// Public:

/// What `init` can raise.
pub const InitError = error{
    /// A profile with no keys to run on.
    ZixWebrtc_MediaSrtcp_UnsupportedProfile,
};

/// What `unprotect` can raise.
pub const OpenError = error{
    /// The tag does not match, so the packet is not from the peer that holds the key.
    ZixWebrtc_MediaSrtcp_AuthenticationFailed,
    /// An index already accepted, or too old to tell apart from one.
    ZixWebrtc_MediaSrtcp_Replayed,
    /// A payload past what one counter block may cover.
    ZixWebrtc_MediaSrtcp_SegmentTooLong,
    /// Too short to hold a common header and a sender identifier.
    ZixWebrtc_MediaSrtcp_Truncated,
};

/// What `protect` can raise.
pub const ProtectError = error{
    /// Every index this key may use has been used. The association has to be re-keyed.
    ZixWebrtc_MediaSrtcp_IndexExhausted,
    /// No room in the buffer for the index and the tag.
    ZixWebrtc_MediaSrtcp_NoSpace,
    /// A payload past what one counter block may cover.
    ZixWebrtc_MediaSrtcp_SegmentTooLong,
    /// Too short to hold a common header and a sender identifier.
    ZixWebrtc_MediaSrtcp_Truncated,
};

pub const Error = InitError || OpenError || ProtectError;

/// Derive the session keys and open a control path.
///
/// Param:
/// negotiated - exporter.SrtpProfile
/// master_key - [srtp_key.MASTER_KEY_LEN]u8
/// master_salt - [srtp_key.MASTER_SALT_LEN]u8
///
/// Return:
/// - Session
/// - Error.ZixWebrtc_MediaSrtcp_UnsupportedProfile
pub fn init(
    negotiated: exporter.SrtpProfile,
    master_key: [srtp_key.MASTER_KEY_LEN]u8,
    master_salt: [srtp_key.MASTER_SALT_LEN]u8,
) InitError!Self {
    const parameters = profile.parametersFor(
        negotiated,
    ) catch |err| switch (err) {
        else => return InitError.ZixWebrtc_MediaSrtcp_UnsupportedProfile,
    };

    return .{
        .keys = srtp_key.rtcpKeys(master_key, master_salt),
        .tag_len = parameters.rtcp_tag_len,
        .send_index = 0,
        .replay = .{},
    };
}

/// How many bytes protection adds.
///
/// Return:
/// - usize
pub fn overhead(self: Self) usize {
    return srtcp.INDEX_LEN + self.tag_len;
}

/// Protect a compound packet in place (RFC 3711 3.4).
///
/// Note:
/// - `buffer` holds the plain compound packet at its start and must have `overhead()` bytes
///   spare behind it.
///
/// Param:
/// buffer - []u8 (working buffer, rewritten in place)
/// packet_len - usize (how much of it is the plain compound packet)
///
/// Return:
/// - []const u8, the protected packet
/// - Error.ZixWebrtc_MediaSrtcp_Truncated, Error.ZixWebrtc_MediaSrtcp_NoSpace,
///   Error.ZixWebrtc_MediaSrtcp_SegmentTooLong, Error.ZixWebrtc_MediaSrtcp_IndexExhausted
pub fn protect(self: *Self, buffer: []u8, packet_len: usize) ProtectError![]const u8 {
    if (packet_len > buffer.len) return ProtectError.ZixWebrtc_MediaSrtcp_Truncated;
    if (packet_len < srtcp.ENCRYPTED_FROM) return ProtectError.ZixWebrtc_MediaSrtcp_Truncated;
    if (buffer.len -
        packet_len < self.overhead()) return ProtectError.ZixWebrtc_MediaSrtcp_NoSpace;
    if (self.send_index > srtcp.MAX_INDEX) {
        return ProtectError.ZixWebrtc_MediaSrtcp_IndexExhausted;
    }

    const ssrc = rtcp.senderSsrc(
        buffer[0..packet_len],
    ) catch |err| switch (err) {
        else => return ProtectError.ZixWebrtc_MediaSrtcp_Truncated,
    };
    const index = self.send_index;

    const block = cipher.counterBlock(self.keys.cipher_salt, ssrc, index);
    cipher.apply(
        buffer[srtcp.ENCRYPTED_FROM..packet_len],
        self.keys.cipher_key,
        block,
    ) catch |err| return srtpCipherProtectError(err);

    const authenticated_len = packet_len + srtcp.INDEX_LEN;
    std.mem.writeInt(u32, buffer[packet_len..][0..4], srtcp.ENCRYPTED_FLAG | index, .big);

    srtp_auth.tagRtcp(
        buffer[authenticated_len..][0..self.tag_len],
        self.keys.auth_key,
        buffer[0..authenticated_len],
    ) catch |err| switch (err) {
        // The tag length comes from the profile table, which holds only lengths the tag allows.
        error.ZixWebrtc_MediaSrtpAuth_BadTagLength => unreachable,
    };

    self.send_index += 1;

    return buffer[0 .. authenticated_len + self.tag_len];
}

/// Open a protected compound packet in place (RFC 3711 3.4).
///
/// Param:
/// packet - []u8 (one received packet, index and tag included, rewritten in place)
///
/// Return:
/// - []const u8, the plain compound packet
/// - Error.ZixWebrtc_MediaSrtcp_Truncated, Error.ZixWebrtc_MediaSrtcp_Replayed,
///   Error.ZixWebrtc_MediaSrtcp_AuthenticationFailed, Error.ZixWebrtc_MediaSrtcp_SegmentTooLong
pub fn unprotect(self: *Self, packet: []u8) OpenError![]const u8 {
    const trailer = srtcp.INDEX_LEN + self.tag_len;

    if (packet.len < srtcp.ENCRYPTED_FROM +
        trailer) return OpenError.ZixWebrtc_MediaSrtcp_Truncated;

    const authenticated_len = packet.len - self.tag_len;
    const body_len = authenticated_len - srtcp.INDEX_LEN;
    const word = std.mem.readInt(u32, packet[body_len..][0..4], .big);
    const index = word & srtcp.MAX_INDEX;

    if (!self.replay.isNew(index)) return OpenError.ZixWebrtc_MediaSrtcp_Replayed;

    srtp_auth.verifyRtcp(
        packet[authenticated_len..],
        self.keys.auth_key,
        packet[0..authenticated_len],
    ) catch |failure| return switch (failure) {
        error.ZixWebrtc_MediaSrtpAuth_AuthenticationFailed => {
            return OpenError.ZixWebrtc_MediaSrtcp_AuthenticationFailed;
        },
        error.ZixWebrtc_MediaSrtpAuth_BadTagLength => unreachable,
    };

    if (word & srtcp.ENCRYPTED_FLAG != 0) {
        const ssrc = rtcp.senderSsrc(
            packet[0..body_len],
        ) catch |err| switch (err) {
            else => return OpenError.ZixWebrtc_MediaSrtcp_Truncated,
        };
        const block = cipher.counterBlock(self.keys.cipher_salt, ssrc, index);

        cipher.apply(
            packet[srtcp.ENCRYPTED_FROM..body_len],
            self.keys.cipher_key,
            block,
        ) catch |err| return srtpCipherOpenError(err);
    }

    self.replay.accept(index);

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

/// A receiver report with one block, which is what a peer sends every few seconds.
fn plainCompound(buffer: []u8) !usize {
    const blocks = [_]report.ReportBlock{.{
        .source = 0x0BADF00D,
        .fraction_lost = 12,
        .packets_lost = 34,
        .highest_sequence = 500,
        .jitter = 7,
        .last_sender_report = 0xAABBCCDD,
        .delay_since_last_sender_report = 65536,
    }};

    return (try report.writeReceiverReport(buffer, 0xDEADBEEF, &blocks)).len;
}

test "zix webrtc media: srtcp protect, a compound packet opens back to what went in" {
    var pair = try Pair.open();
    var buffer: [64]u8 = undefined;

    const packet_len = try plainCompound(&buffer);
    const original: [64]u8 = buffer;

    const protected = try pair.sender.protect(&buffer, packet_len);

    try std.testing.expectEqual(packet_len + srtcp.INDEX_LEN + 10, protected.len);

    var received: [64]u8 = undefined;
    @memcpy(received[0..protected.len], protected);

    const opened = try pair.receiver.unprotect(received[0..protected.len]);

    try std.testing.expectEqualSlices(u8, original[0..packet_len], opened);

    // And it is still a compound packet the walk understands.
    const parsed = try report.readReceiverReport(blk: {
        var walk = try rtcp.begin(opened);
        break :blk walk.next().?;
    });

    try std.testing.expectEqual(@as(u32, 0xDEADBEEF), parsed.ssrc);
    try std.testing.expectEqual(@as(u32, 0x0BADF00D), parsed.blocks.at(0).?.source);
}

test "zix webrtc media: srtcp protect, the first eight bytes stay readable" {
    var pair = try Pair.open();
    var buffer: [64]u8 = undefined;

    const packet_len = try plainCompound(&buffer);
    const header: [srtcp.ENCRYPTED_FROM]u8 = buffer[0..srtcp.ENCRYPTED_FROM].*;
    const body: [8]u8 = buffer[8..16].*;

    const protected = try pair.sender.protect(&buffer, packet_len);

    // A receiver needs the sender identifier before it can build a counter block, so those eight
    // bytes cannot be encrypted.
    try std.testing.expectEqualSlices(u8, &header, protected[0..srtcp.ENCRYPTED_FROM]);
    try std.testing.expectEqual(@as(u32, 0xDEADBEEF), try rtcp.senderSsrc(protected));

    // Everything behind them is.
    try std.testing.expect(!std.mem.eql(u8, &body, protected[8..16]));
}

test "zix webrtc media: srtcp protect, the index word carries the encrypted flag" {
    var pair = try Pair.open();
    var buffer: [64]u8 = undefined;

    const packet_len = try plainCompound(&buffer);
    const protected = try pair.sender.protect(&buffer, packet_len);
    const word = std.mem.readInt(u32, protected[packet_len..][0..4], .big);

    try std.testing.expect(word & srtcp.ENCRYPTED_FLAG != 0);
    try std.testing.expectEqual(@as(u32, 0), word & srtcp.MAX_INDEX);
}

test "zix webrtc media: srtcp protect, the index counts up per packet" {
    var pair = try Pair.open();

    for (0..4) |expected| {
        var buffer: [64]u8 = undefined;
        const packet_len = try plainCompound(&buffer);
        const protected = try pair.sender.protect(&buffer, packet_len);
        const word = std.mem.readInt(u32, protected[packet_len..][0..4], .big);

        try std.testing.expectEqual(@as(u32, @intCast(expected)), word & srtcp.MAX_INDEX);

        var received: [64]u8 = undefined;
        @memcpy(received[0..protected.len], protected);
        _ = try pair.receiver.unprotect(received[0..protected.len]);
    }

    try std.testing.expectEqual(@as(u32, 4), pair.sender.send_index);
}

test "zix webrtc media: srtcp unprotect, a changed index is refused" {
    // The index is inside the tag on purpose. Without that, moving it makes the receiver decrypt
    // with a counter block the sender never used.
    var pair = try Pair.open();
    var buffer: [64]u8 = undefined;

    const packet_len = try plainCompound(&buffer);
    const protected = try pair.sender.protect(&buffer, packet_len);

    var received: [64]u8 = undefined;
    @memcpy(received[0..protected.len], protected);
    std.mem.writeInt(u32, received[packet_len..][0..4], srtcp.ENCRYPTED_FLAG | 99, .big);

    try std.testing.expectError(
        error.ZixWebrtc_MediaSrtcp_AuthenticationFailed,
        pair.receiver.unprotect(received[0..protected.len]),
    );
}

test "zix webrtc media: srtcp unprotect, a tampered body is refused" {
    var pair = try Pair.open();
    var buffer: [64]u8 = undefined;

    const packet_len = try plainCompound(&buffer);
    const protected = try pair.sender.protect(&buffer, packet_len);

    var received: [64]u8 = undefined;
    @memcpy(received[0..protected.len], protected);
    received[srtcp.ENCRYPTED_FROM] ^= 0x01;

    try std.testing.expectError(
        error.ZixWebrtc_MediaSrtcp_AuthenticationFailed,
        pair.receiver.unprotect(received[0..protected.len]),
    );

    // The readable part is authenticated too.
    @memcpy(received[0..protected.len], protected);
    received[5] ^= 0x01;
    try std.testing.expectError(
        error.ZixWebrtc_MediaSrtcp_AuthenticationFailed,
        pair.receiver.unprotect(received[0..protected.len]),
    );
}

test "zix webrtc media: srtcp unprotect, the same packet twice is refused" {
    var pair = try Pair.open();
    var buffer: [64]u8 = undefined;

    const packet_len = try plainCompound(&buffer);
    const protected = try pair.sender.protect(&buffer, packet_len);

    var first: [64]u8 = undefined;
    var second: [64]u8 = undefined;
    @memcpy(first[0..protected.len], protected);
    @memcpy(second[0..protected.len], protected);

    _ = try pair.receiver.unprotect(first[0..protected.len]);

    try std.testing.expectError(
        error.ZixWebrtc_MediaSrtcp_Replayed,
        pair.receiver.unprotect(second[0..protected.len]),
    );
}

test "zix webrtc media: srtcp unprotect, an unencrypted packet is left alone" {
    // RFC 3550 9.1 lets a compound be split into an encrypted half and a clear one, and the flag
    // is how the receiver is told which it has.
    var pair = try Pair.open();
    var buffer: [64]u8 = undefined;

    const packet_len = try plainCompound(&buffer);
    const original: [64]u8 = buffer;

    std.mem.writeInt(u32, buffer[packet_len..][0..4], 5, .big);

    const authenticated_len = packet_len + srtcp.INDEX_LEN;
    try srtp_auth.tagRtcp(
        buffer[authenticated_len..][0..10],
        pair.sender.keys.auth_key,
        buffer[0..authenticated_len],
    );

    const opened = try pair.receiver.unprotect(buffer[0 .. authenticated_len + 10]);

    try std.testing.expectEqualSlices(u8, original[0..packet_len], opened);
}

test "zix webrtc media: srtcp, two packets never share keystream" {
    var pair = try Pair.open();

    var first: [64]u8 = undefined;
    var second: [64]u8 = undefined;

    const first_len = try plainCompound(&first);
    const second_len = try plainCompound(&second);

    const first_protected = try pair.sender.protect(&first, first_len);
    const second_protected = try pair.sender.protect(&second, second_len);

    try std.testing.expect(!std.mem.eql(
        u8,
        first_protected[srtcp.ENCRYPTED_FROM..first_len],
        second_protected[srtcp.ENCRYPTED_FROM..second_len],
    ));
}

test "zix webrtc media: srtcp, the short tag profile still tags rtcp with ten bytes" {
    // The trap RFC 5764 4.1.2 sets: one profile, two tag lengths.
    var sender = try Self.init(.SRTP_AES128_CM_HMAC_SHA1_32, TEST_MASTER_KEY, TEST_MASTER_SALT);
    var receiver = try Self.init(
        .SRTP_AES128_CM_HMAC_SHA1_32,
        TEST_MASTER_KEY,
        TEST_MASTER_SALT,
    );

    try std.testing.expectEqual(@as(usize, 10), sender.tag_len);
    try std.testing.expectEqual(@as(usize, srtcp.INDEX_LEN + 10), sender.overhead());

    var buffer: [64]u8 = undefined;
    const packet_len = try plainCompound(&buffer);
    const protected = try sender.protect(&buffer, packet_len);

    try std.testing.expectEqual(packet_len + srtcp.INDEX_LEN + 10, protected.len);

    var received: [64]u8 = undefined;
    @memcpy(received[0..protected.len], protected);
    _ = try receiver.unprotect(received[0..protected.len]);
}

test "zix webrtc media: srtcp, the control keys are not the media keys" {
    var control = try Self.init(.SRTP_AES128_CM_HMAC_SHA1_80, TEST_MASTER_KEY, TEST_MASTER_SALT);
    const media = srtp_key.rtpKeys(TEST_MASTER_KEY, TEST_MASTER_SALT);

    try std.testing.expect(!std.mem.eql(u8, &control.keys.cipher_key, &media.cipher_key));
    try std.testing.expect(!std.mem.eql(u8, &control.keys.auth_key, &media.auth_key));
    try std.testing.expect(!std.mem.eql(u8, &control.keys.cipher_salt, &media.cipher_salt));
}

test "zix webrtc media: srtcp init, a profile with no keys is refused" {
    try std.testing.expectError(
        error.ZixWebrtc_MediaSrtcp_UnsupportedProfile,
        Self.init(.SRTP_NULL_HMAC_SHA1_32, TEST_MASTER_KEY, TEST_MASTER_SALT),
    );
}

test "zix webrtc media: srtcp protect, the limits are refused" {
    var pair = try Pair.open();
    var buffer: [64]u8 = undefined;

    const packet_len = try plainCompound(&buffer);

    // No room for the index and the tag.
    try std.testing.expectError(
        error.ZixWebrtc_MediaSrtcp_NoSpace,
        pair.sender.protect(buffer[0 .. packet_len + 5], packet_len),
    );

    // Shorter than a common header and a sender identifier.
    try std.testing.expectError(
        error.ZixWebrtc_MediaSrtcp_Truncated,
        pair.sender.protect(&buffer, 7),
    );
    try std.testing.expectError(
        error.ZixWebrtc_MediaSrtcp_Truncated,
        pair.sender.protect(&buffer, buffer.len + 1),
    );
}

test "zix webrtc media: srtcp protect, an exhausted index is refused rather than reused" {
    var session = try Self.init(.SRTP_AES128_CM_HMAC_SHA1_80, TEST_MASTER_KEY, TEST_MASTER_SALT);
    session.send_index = srtcp.MAX_INDEX;

    var buffer: [64]u8 = undefined;
    const packet_len = try plainCompound(&buffer);

    // The last legal index still goes out.
    _ = try session.protect(&buffer, packet_len);

    // The next one does not, because reusing an index reuses a counter block.
    var again: [64]u8 = undefined;
    const again_len = try plainCompound(&again);

    try std.testing.expectError(
        error.ZixWebrtc_MediaSrtcp_IndexExhausted,
        session.protect(&again, again_len),
    );
}

test "zix webrtc media: srtcp unprotect, a packet too short for the trailer is refused" {
    var pair = try Pair.open();
    var packet: [16]u8 = @splat(0);

    try std.testing.expectError(
        error.ZixWebrtc_MediaSrtcp_Truncated,
        pair.receiver.unprotect(&packet),
    );
    try std.testing.expectError(
        error.ZixWebrtc_MediaSrtcp_Truncated,
        pair.receiver.unprotect(packet[0..4]),
    );
}

test "zix webrtc media: srtcp, packets arriving out of order both open" {
    var pair = try Pair.open();

    var packets: [3][64]u8 = undefined;
    var lengths: [3]usize = undefined;

    for (0..3) |index| {
        const packet_len = try plainCompound(&packets[index]);
        const protected = try pair.sender.protect(&packets[index], packet_len);
        lengths[index] = protected.len;
    }

    _ = try pair.receiver.unprotect(packets[2][0..lengths[2]]);
    _ = try pair.receiver.unprotect(packets[0][0..lengths[0]]);
    _ = try pair.receiver.unprotect(packets[1][0..lengths[1]]);

    try std.testing.expectError(
        error.ZixWebrtc_MediaSrtcp_Replayed,
        pair.receiver.unprotect(packets[1][0..lengths[1]]),
    );
}

