//! ZIX Webrtc media srtp
//!
//! ### file: src/zix/udp/webrtc/media/srtp.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! SRTP packet protection (RFC 3711 3.1, 3.3).
//!
//! ### note:
//!
//! - The RTP header stays in the clear. Only the payload is encrypted, and the tag covers header
//!   and payload together, which is what lets a forwarder read a sequence number without holding
//!   the key of the stream it is reading.
//! - Order matters on the way in: check the replay list, then verify the tag, then decrypt, then
//!   record the index. Decrypting first wastes work on forged packets, and recording first lets
//!   a forged index drag the rollover counter forward and lock out the real stream.
//! - Both directions work in place. A forwarder handles every packet twice, once to open and
//!   once to re-protect, and copying the payload each time is work with nothing to show for it.
//! - There is one of these per direction per stream. Two directions share a master key but
//!   derive different session keys from it, and two streams under one key are separated only by
//!   their SSRC inside the counter block.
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
const srtp_auth = @import("srtp_auth.zig");

// --------------------------------------------------------- //
// Public:

/// The most bytes protection adds to a packet.
pub const MAX_OVERHEAD: usize = srtp_auth.LONG_TAG_LEN;

/// One direction of one stream.
pub const Session = @import("srtp/Session.zig");

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const srtcp = @import("srtcp.zig");

test "zix webrtc media: srtp, MAX_OVERHEAD is the long tag" {
    try std.testing.expectEqual(@as(usize, 10), MAX_OVERHEAD);
}

test "zix webrtc media: srtp, a control packet grows by the index on top" {
    try std.testing.expectEqual(MAX_OVERHEAD + srtcp.INDEX_LEN, srtcp.MAX_OVERHEAD);
}

