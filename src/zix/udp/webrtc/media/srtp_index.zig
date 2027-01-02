//! ZIX Webrtc media srtp index
//!
//! ### file: src/zix/udp/webrtc/media/srtp_index.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! SRTP packet index and replay list (RFC 3711 3.3.1, 3.3.2, Appendix A).
//!
//! ### note:
//!
//! - The counter is guessed from the highest sequence number seen so far, choosing between the
//!   current counter and its neighbours so the index lands closest to what was expected. A
//!   packet that arrives 2^15 out of order is guessed wrong, which is the documented limit of
//!   the scheme and far past what a live stream does.
//! - Estimating and accepting are two calls, deliberately. RFC 3711 3.3.1 only updates the
//!   stored counter AFTER the packet authenticates, so a forged packet with a wild sequence
//!   number cannot drag the counter forward and lock out the real stream behind it.
//! - The replay list keeps the same shape: check before doing the expensive work, record after
//!   it passes. src/tls/dtls_record.zig has a sibling window for DTLS records, kept separate on
//!   purpose because that one indexes an explicit sequence number and this one indexes a guess.
//! - Bit 0 of the mask is the highest index itself, so index 0 is accepted exactly once even
//!   though the window starts at zero.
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

/// How many values an RTP sequence number has.
pub const SEQUENCE_SPAN: i64 = 1 << 16;

/// Half of that, the point the estimate turns on (RFC 3711 Appendix A).
pub const SEQUENCE_MIDPOINT: i64 = 1 << 15;

/// How far back the replay list remembers. RFC 3711 3.3.2 requires at least 64.
pub const REPLAY_WINDOW_BITS: u48 = 64;

/// One packet's place in the stream.
pub const Index = @import("srtp_index/Index.zig");

/// The receiver-side rollover counter and highest sequence number (RFC 3711 3.3.1).
pub const Estimator = @import("srtp_index/Estimator.zig");

/// The replay list, as a sliding window over accepted indices (RFC 3711 3.3.2).
pub const ReplayList = @import("srtp_index/ReplayList.zig");

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc media: srtp index, the midpoint is half the span" {
    try std.testing.expectEqual(SEQUENCE_SPAN, 2 * SEQUENCE_MIDPOINT);
}

test "zix webrtc media: srtp index, the replay window meets the RFC 3711 minimum" {
    try std.testing.expect(REPLAY_WINDOW_BITS >= 64);
}

