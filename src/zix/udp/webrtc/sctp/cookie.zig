//! ZIX Webrtc sctp cookie
//!
//! ### file: src/zix/udp/webrtc/sctp/cookie.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! SCTP state cookie (RFC 9260 5.1.3).
//!
//! ### note:
//!
//! - The COOKIE ECHO chunk value is exactly this blob, so `verify` takes that value directly.
//! - The MAC covers the ports as well as the parameters. Two associations can share one DTLS
//!   connection (RFC 8261 6.1), so a cookie minted for one port pair must not be echoed on
//!   another.
//! - Cookies expire. RFC 9260 16 sets Valid.Cookie.Life to 60 seconds, and a cookie past that is
//!   answered with a Stale Cookie error carrying how late it was, not silently dropped. That is
//!   why staleness comes back as a number rather than a bool.
//! - The clock is the caller's. Nothing here reads a timer, which keeps the file testable and
//!   matches how the DTLS retransmit timers already work.
//! - Rotating the secret keeps the previous one usable for one more period, so a handshake in
//!   flight across the change still completes.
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

const HmacSha256 = std.crypto.auth.hmac.sha2.HmacSha256;

// --------------------------------------------------------- //
// Public:

/// Cookie signing secret width, one SHA-256 block.
pub const SECRET_LEN: usize = 32;

/// Width of the MAC that closes the cookie.
pub const MAC_LEN: usize = HmacSha256.mac_length;

/// Signed part of the cookie, everything before the MAC.
pub const BODY_LEN: usize = 48;

/// Total cookie width. Fixed, so a builder can size its buffer up front.
pub const COOKIE_LEN: usize = BODY_LEN + MAC_LEN;

/// How long a cookie stays usable (RFC 9260 16, Valid.Cookie.Life).
pub const DEFAULT_LIFETIME_MS: u64 = 60_000;

/// Layout marker, so a rotation of the fields cannot be mistaken for a valid old cookie.
pub const VERSION: u8 = 1;

/// What a COOKIE ECHO turned out to be.
pub const Outcome = union(enum) {
    /// The MAC verified and the cookie is inside its lifetime.
    VALID: Contents,
    /// The MAC verified but the cookie is too old, by this many milliseconds.
    STALE: u64,
    /// Malformed, or signed by a secret this endpoint does not hold.
    INVALID,
};

/// Everything the responder has to remember between the INIT and the COOKIE ECHO.
pub const Contents = @import("cookie/Contents.zig");

/// Signs and verifies cookies for one endpoint.
pub const Signer = @import("cookie/Signer.zig");

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: cookie, COOKIE_LEN is the body and the mac" {
    try std.testing.expectEqual(@as(usize, 80), COOKIE_LEN);
}

test "zix webrtc sctp: cookie, the secret is as wide as the mac" {
    try std.testing.expectEqual(SECRET_LEN, MAC_LEN);
}

test "zix webrtc sctp: cookie, DEFAULT_LIFETIME_MS is the RFC 9260 minute" {
    try std.testing.expectEqual(@as(u64, 60 * std.time.ms_per_s), DEFAULT_LIFETIME_MS);
}

