//! ZIX Webrtc ice lite
//!
//! ### file: src/zix/udp/webrtc/ice/lite.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! ICE-lite connectivity check responder (RFC 8445 4.2 / 7.3).
//!
//! ### note:
//!
//! - A lite agent is always the controlled one (RFC 8445 6.1.1). It cannot take the controlling
//!   role, so a peer that also claims to be controlled is an unresolvable conflict and gets 487
//!   every time. A full agent would compare tiebreakers and one side would switch, which is why
//!   there is no tiebreaker in this file at all.
//! - Every check is authenticated. Unlike plain STUN binding, a check without USERNAME and
//!   MESSAGE-INTEGRITY is answered with an error, and one whose MAC does not verify never
//!   reaches the response path.
//! - FINGERPRINT is required, not optional. It is what separates a check from the DTLS and media
//!   traffic sharing the port, and RFC 8445 7.1.1 has the sender include it on every check.
//! - Consent freshness (RFC 7675) is a full agent's job. A lite agent sends nothing, so it has
//!   no consent timer, which is what keeps this file free of any clock.
//!
//! Usage:
//! ```zig
//! var responder: lite.Responder = .{
//!     .local = .{ .ufrag = local_ufrag, .password = local_password },
//!     .remote_ufrag = remote_ufrag,
//! };
//!
//! fn handler(datagram: []const u8, peer: *const std.Io.net.IpAddress, sink: *zix.Udp.Sink) void
//! {
//!     var buf: [lite.MAX_RESPONSE_BYTES]u8 = undefined;
//!     const outcome = responder.respond(datagram, peer, &buf);
//!
//!     if (outcome.reply) |reply| sink.replyTo(peer, reply);
//!     if (outcome.nominated) startDtls(peer);
//! }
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

// --------------------------------------------------------- //
// Public:

/// Largest response this file can produce. A caller that sizes its buffer to this never loses a
/// reply to a short buffer.
///
/// Note:
/// - Worst case is the 420 response: 20 header, 28 ERROR-CODE, 20 UNKNOWN-ATTRIBUTES, 24
///   MESSAGE-INTEGRITY, 8 FINGERPRINT. A success response is 76 bytes at most, on an IPv6 peer.
pub const MAX_RESPONSE_BYTES: usize = 128;

/// The request was missing the attributes every check must carry (RFC 8489 9.1.3).
pub const ERROR_BAD_REQUEST: u16 = 400;

/// The credentials did not match (RFC 8489 9.1.3).
pub const ERROR_UNAUTHORIZED: u16 = 401;

/// The request held a comprehension-required attribute this responder does not know
/// (RFC 8489 6.3.1).
pub const ERROR_UNKNOWN_ATTRIBUTE: u16 = 420;

/// Both peers claimed the same ICE role (RFC 8445 7.3.1.1).
pub const ERROR_ROLE_CONFLICT: u16 = 487;

/// What one datagram did.
pub const Outcome = @import("lite/Outcome.zig");

/// One ice-lite agent, for one session.
pub const Responder = @import("lite/Responder.zig");

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const stun_binding = @import("../stun/binding.zig");

test "zix webrtc ice: lite, MAX_RESPONSE_BYTES covers a plain binding response" {
    try std.testing.expect(MAX_RESPONSE_BYTES >= stun_binding.MAX_RESPONSE_BYTES);
}

test "zix webrtc ice: lite, every error code is a request failure" {
    const codes = [_]u16{
        ERROR_BAD_REQUEST,
        ERROR_UNAUTHORIZED,
        ERROR_UNKNOWN_ATTRIBUTE,
        ERROR_ROLE_CONFLICT,
    };

    for (codes) |code| try std.testing.expect(code >= 400 and code < 500);
}

