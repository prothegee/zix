//! ZIX Webrtc sctp association
//!
//! ### file: src/zix/udp/webrtc/sctp/association.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! SCTP association (RFC 9260 4, 5, 9, over DTLS per RFC 8261).
//!
//! ### note:
//!
//! - The responder keeps NO state until a COOKIE ECHO comes back. Everything the INIT carried
//!   goes into the signed cookie, which is what makes a flood of INITs cost one hash each
//!   (RFC 9260 5.1.3).
//! - The verification tag is checked on every packet except the ones that cannot carry it yet.
//!   Getting this wrong is the difference between an association and an open port: a packet
//!   with the wrong tag is not from this peer (RFC 9260 8.5).
//! - Acknowledgements go out at once rather than being delayed. Always correct, and one packet
//!   per data packet rather than one per two. Delayed acknowledgement is a policy the layer
//!   above can add, and it needs a timer this file deliberately does not have.
//! - Stream sequence numbers are assigned here, one counter per outbound stream. TSNs are
//!   assigned by the send queue, which is the only thing that knows what is still outstanding.
//! - Fragmentation is by path maximum. A message larger than one packet becomes a run of chunks
//!   with the same stream sequence number, and RFC 9260 forbids interleaving another message
//!   into that run.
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

/// The default SCTP port for a WebRTC data channel (RFC 8831 6.2).
pub const DATA_CHANNEL_PORT: u16 = 5000;

/// Largest reply this file ever builds, which is an INIT ACK carrying a cookie.
pub const MAX_REPLY_BYTES: usize = 256;

/// How many streams one FORWARD TSN names. A data channel abandons one stream at a time, so the
/// ceiling only exists to keep the list on the stack.
pub const MAX_FORWARD_STREAMS: usize = 16;

/// Setup for one association.
pub const Config = @import("association/Config.zig");

/// The random numbers an association needs at birth.
pub const Identity = @import("association/Identity.zig");

/// What handling one packet did.
pub const Outcome = @import("association/Outcome.zig");

/// One SCTP association over one DTLS connection.
pub const Association = @import("association/Association.zig");

/// How one message is sent.
pub const SendOptions = @import("association/SendOptions.zig");

/// Where the association is (RFC 9260 4).
pub const State = @import("association/state.zig").State;

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const cookie = @import("cookie.zig");

test "zix webrtc sctp: association, DATA_CHANNEL_PORT is 5000" {
    try std.testing.expectEqual(@as(u16, 5000), DATA_CHANNEL_PORT);
}

test "zix webrtc sctp: association, MAX_REPLY_BYTES leaves room around the cookie" {
    try std.testing.expect(MAX_REPLY_BYTES > cookie.COOKIE_LEN);
}

test "zix webrtc sctp: association, a forward can name more than one stream" {
    try std.testing.expect(MAX_FORWARD_STREAMS > 1);
}

