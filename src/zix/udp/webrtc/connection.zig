//! ZIX Webrtc connection
//!
//! ### file: src/zix/udp/webrtc/connection.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! WebRTC connection: one peer, and the four layers a datagram from it can belong to.
//!
//! ### note:
//!
//! - One connection is one peer address. A peer that migrates to a new address is a new
//!   connection to this file, which is correct for ICE-lite: the address that answers checks is
//!   the pair, and a changed address is a new pair the peer has to nominate.
//! - The layers are built in the order the wire builds them. There is no SCTP association until
//!   the DTLS handshake finishes, because the keys that protect it do not exist before then.
//! - Errors from a peer are the peer's problem. A malformed SCTP packet, a check that fails
//!   authentication, and a handshake message out of order all leave the connection alive,
//!   because the alternative is letting anyone who can guess an address end someone else's
//!   session.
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
const datachannel = @import("datachannel/peer.zig");
const dtls_session = @import("dtls_session.zig");

// --------------------------------------------------------- //
// Public:

/// What a DTLS record adds around one SCTP packet: the header, the explicit nonce, and the tag.
pub const DTLS_OVERHEAD: usize = 13 + 8 + 16;

/// The identifier zix puts on the control packets it sends.
///
/// Note:
/// - A forwarder sends no media of its own, so it needs one identifier for the whole control
///   path rather than one per stream. What matters is only that it is not a stream identifier
///   any peer is sending under, and a browser draws those at random across the full range.
pub const FORWARDER_SSRC: u32 = 0x7A69_7800;

/// How many packets one received datagram may leave queued for sending.
///
/// Note:
/// - One datagram normally produces one, being the acknowledgement for the packet it carried.
///   Past this ceiling the rest are not built, and SCTP retransmits whatever went
///   unacknowledged.
pub const MAX_QUEUED: usize = 8;

/// The random values one connection needs at birth.
pub const Secrets = @import("connection/Secrets.zig");

/// What one connection is built with. Assembled by the engine from its config.
pub const Options = @import("connection/Options.zig");

/// What one datagram, or one tick, did.
pub const Outcome = @import("connection/Outcome.zig");

/// One WebRTC peer.
pub const Connection = @import("connection/Connection.zig");

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const dtls_record = @import("tlz").Dtls.record;

test "zix webrtc: connection, DTLS_OVERHEAD is the header, nonce, and tag of one record" {
    try std.testing.expectEqual(@as(usize, 37), DTLS_OVERHEAD);
    try std.testing.expect(DTLS_OVERHEAD > dtls_record.HEADER_LEN);
}

test "zix webrtc: connection, FORWARDER_SSRC is not the unset identifier 0" {
    try std.testing.expect(FORWARDER_SSRC != 0);
}

test "zix webrtc: connection, MAX_QUEUED holds more than one reply" {
    try std.testing.expect(MAX_QUEUED > 1);
}

