//! ZIX Webrtc dispatch secrets
//!
//! ### file: src/zix/udp/webrtc/dispatch/secrets.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Draws the random values one new peer starts with.
//!
//! ### note:
//!
//! An SCTP tag of 0 is reserved for the packet that carries an INIT (RFC 9260 3.1), so a drawn
//! 0 becomes 1.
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
const Secrets = @import("../connection/Secrets.zig");

// --------------------------------------------------------- //
// Private:

/// Move the reserved tag 0 to 1.
fn usableTag(drawn: u32) u32 {
    return if (drawn == 0) 1 else drawn;
}

/// Spread one block of random bytes over the fields.
fn fromBytes(bytes: *const [RANDOM_LEN]u8) Secrets {
    var secrets: Secrets = undefined;
    var pos: usize = 0;

    inline for (.{ "dtls_cookie", "sctp_cookie", "server_random", "server_eph_secret" }) |name| {
        const field = &@field(secrets, name);
        @memcpy(field, bytes[pos..][0..field.len]);
        pos += field.len;
    }

    secrets.sctp_tag = usableTag(std.mem.readInt(u32, bytes[pos..][0..4], .little));
    secrets.sctp_initial_tsn = std.mem.readInt(u32, bytes[pos + 4 ..][0..4], .little);

    return secrets;
}

// --------------------------------------------------------- //
// Public:

/// Random bytes one peer takes.
pub const RANDOM_LEN: usize = size: {
    const fields: Secrets = undefined;

    break :size fields.dtls_cookie.len + fields.sctp_cookie.len +
        fields.server_random.len + fields.server_eph_secret.len + 2 * @sizeOf(u32);
};

/// Draw the values for one new peer.
///
/// Param:
/// io - std.Io (source of the randomness)
///
/// Return:
/// - ?Secrets (null when the system has no entropy, the peer is not opened then)
pub fn draw(io: std.Io) ?Secrets {
    var bytes: [RANDOM_LEN]u8 = undefined;
    io.randomSecure(&bytes) catch |err| switch (err) {
        error.EntropyUnavailable, error.Canceled => return null,
    };

    return fromBytes(&bytes);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc dispatch: secrets, two draws differ in every field" {
    const first = draw(std.testing.io).?;
    const second = draw(std.testing.io).?;

    try std.testing.expect(!std.mem.eql(u8, &first.dtls_cookie, &second.dtls_cookie));
    try std.testing.expect(!std.mem.eql(u8, &first.sctp_cookie, &second.sctp_cookie));
    try std.testing.expect(!std.mem.eql(u8, &first.server_random, &second.server_random));
    try std.testing.expect(
        !std.mem.eql(u8, &first.server_eph_secret, &second.server_eph_secret),
    );
}

test "zix webrtc dispatch: secrets, the reserved tag 0 becomes 1" {
    const zeros: [RANDOM_LEN]u8 = @splat(0);

    try std.testing.expectEqual(@as(u32, 1), fromBytes(&zeros).sctp_tag);
    try std.testing.expectEqual(@as(u32, 0), fromBytes(&zeros).sctp_initial_tsn);
}

test "zix webrtc dispatch: secrets, a tag past 0 is kept" {
    const ones: [RANDOM_LEN]u8 = @splat(0xFF);

    try std.testing.expectEqual(@as(u32, 0xFFFF_FFFF), fromBytes(&ones).sctp_tag);
}

test "zix webrtc dispatch: secrets, no two fields share bytes" {
    var counted: [RANDOM_LEN]u8 = undefined;
    for (&counted, 0..) |*byte, i| byte.* = @truncate(i);

    const secrets = fromBytes(&counted);

    try std.testing.expectEqual(@as(u8, 0), secrets.dtls_cookie[0]);
    try std.testing.expectEqual(@as(u8, secrets.dtls_cookie.len), secrets.sctp_cookie[0]);
    try std.testing.expect(secrets.server_random[0] != secrets.server_eph_secret[0]);
}

