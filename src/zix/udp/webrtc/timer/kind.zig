//! ZIX Webrtc timer kind
//!
//! ### file: src/zix/udp/webrtc/timer/kind.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The deadlines one peer can have outstanding.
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

// --------------------------------------------------------- //
// Public:

/// The deadlines one peer can have outstanding.
pub const Kind = enum {
    /// A DTLS handshake flight is outstanding and the peer has not answered (RFC 6347 4.2.4.1).
    DTLS_RETRANSMIT,
    /// SCTP has data outstanding past its retransmission timeout (RFC 9260 6.3).
    SCTP_RETRANSMIT,
    /// Consent to keep sending expires (RFC 7675 5.1).
    ICE_CONSENT,
    /// The peer has said nothing for long enough that the engine drops it.
    IDLE,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const timer = @import("../timer.zig");

test "zix webrtc: timer Kind, every kind has a slot below COUNT" {
    for ([_]Kind{
        .DTLS_RETRANSMIT,
        .SCTP_RETRANSMIT,
        .ICE_CONSENT,
        .IDLE,
    }) |kind| {
        try std.testing.expect(@backingInt(kind) < timer.COUNT);
    }
}

test "zix webrtc: timer Kind, a handshake retransmit comes before the idle limit" {
    try std.testing.expect(@backingInt(Kind.DTLS_RETRANSMIT) < @backingInt(Kind.IDLE));
}

