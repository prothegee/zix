//! ZIX Webrtc connection Secrets
//!
//! ### file: src/zix/udp/webrtc/connection/Secrets.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The random values one connection needs at birth.
//!
//! ### note:
//!
//! - Taken from the caller rather than drawn here, so a test can pin them and the engine can
//!   draw them from the one place that is allowed to reach for ambient state.
//! - `server_random` and `server_eph_secret` belong to exactly one handshake and are never
//!   reused across connections.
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
const dtls_cookie_mod = @import("tlz").Dtls.cookie;
const sctp_cookie_mod = @import("../sctp/cookie.zig");

// --------------------------------------------------------- //
// Fields:

/// Signs the DTLS cookie that makes the first ClientHello stateless (RFC 6347 4.2.1).
dtls_cookie: [dtls_cookie_mod.SECRET_LEN]u8,
/// Signs the SCTP state cookie, for the same reason one layer up (RFC 9260 5.1.3).
sctp_cookie: [sctp_cookie_mod.SECRET_LEN]u8,
server_random: [32]u8,
server_eph_secret: [32]u8,
/// The association's initiate tag, which the peer echoes in every packet. Never zero.
sctp_tag: u32,
/// The first TSN the association will use.
sctp_initial_tsn: u32,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testSecrets(tag: u32) Self {
    return .{
        .dtls_cookie = @splat(1),
        .sctp_cookie = @splat(2),
        .server_random = @splat(3),
        .server_eph_secret = @splat(4),
        .sctp_tag = tag,
        .sctp_initial_tsn = 0,
    };
}

test "zix webrtc: Secrets, the two cookie keys are separate" {
    const secrets = testSecrets(7);

    try std.testing.expect(secrets.dtls_cookie[0] != secrets.sctp_cookie[0]);
}

test "zix webrtc: Secrets, the largest tag and a zero first tsn are kept" {
    const secrets = testSecrets(std.math.maxInt(u32));

    try std.testing.expectEqual(@as(u32, 0xFFFF_FFFF), secrets.sctp_tag);
    try std.testing.expectEqual(@as(u32, 0), secrets.sctp_initial_tsn);
}

