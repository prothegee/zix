//! ZIX Webrtc dtls session
//!
//! ### file: src/zix/udp/webrtc/dtls_session.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! WebRTC DTLS session: the per-peer sequencer around the DTLS 1.2 server handshake.
//!
//! ### note:
//!
//! - The cookie exchange keeps no state, which is the point of it (RFC 6347 4.2.1). A
//!   HelloVerifyRequest is therefore queued but never retransmitted on a timer: the answer to a
//!   lost one is the client's own retransmitted ClientHello, which is recomputed into the same
//!   cookie.
//! - The last flight is kept buffered even after the handshake finishes. The side that sent it
//!   owes a retransmission for as long as it keeps the association, or a lost final flight
//!   leaves both ends waiting (RFC 6347 4.2.4).
//! - A flight is handed out in path-sized pieces split on record boundaries, never mid-record. A
//!   record split across two datagrams is one no peer can open.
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

/// Largest handshake message this session reassembles. A ClientHello carrying the extensions a
/// browser sends is a few hundred bytes, so this leaves generous room above it.
pub const MAX_HANDSHAKE_MESSAGE: usize = 2048;

/// Largest ClientKeyExchange body this session holds. A P-256 point is 65 bytes plus its length
/// byte.
pub const MAX_KEY_EXCHANGE: usize = 256;

/// How many application records this session takes out of one datagram.
///
/// Note:
/// - A peer that packs more than this into a single datagram has the rest left unread, and SCTP
///   retransmits what went unacknowledged. Costly rather than lossy, and no peer zix has to
///   answer packs anywhere near this many.
pub const MAX_APP_RECORDS: usize = 16;

/// What one datagram did to the session.
pub const Outcome = @import("dtls_session/Outcome.zig");

/// What the server brings to every handshake it answers.
pub const Options = @import("dtls_session/Options.zig");

/// One DTLS 1.2 server handshake, and the connection it becomes.
pub const Session = @import("dtls_session/Session.zig");

/// Where the handshake has reached.
pub const State = @import("dtls_session/state.zig").State;

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc: dtls_session, MAX_KEY_EXCHANGE holds a P-256 point and its length byte" {
    try std.testing.expect(MAX_KEY_EXCHANGE >= 1 + 65);
}

test "zix webrtc: dtls_session, a hello larger than one datagram can be rebuilt" {
    try std.testing.expect(MAX_HANDSHAKE_MESSAGE > 1500);
}

test "zix webrtc: dtls_session, MAX_APP_RECORDS takes more than one record" {
    try std.testing.expect(MAX_APP_RECORDS > 1);
}

