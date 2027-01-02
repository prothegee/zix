//! ZIX Webrtc media stream set
//!
//! ### file: src/zix/udp/webrtc/media/stream_set.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! SRTP streams of one direction of one peer (RFC 3711 3.2.3, RFC 5764 4.2).
//!
//! ### note:
//!
//! - One master key covers every stream in a direction, and srtp.Session still has to be one per
//!   stream: the rollover counter and the replay list are per stream. Two identifiers sharing a
//!   session read each other's sequence numbers as gaps and wraps, which rejects real packets
//!   and accepts nothing in their place.
//! - A stream is opened on its first packet rather than declared ahead of it. The SDP need not
//!   name an identifier at all, and a browser is free to change one mid-session, so what is on
//!   the wire is the only thing that can be believed.
//! - Bounded and allocation-free. The ceiling is a peer's whole direction: a camera, a
//!   microphone, and the retransmission streams alongside them.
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

/// How many streams one direction of one peer may hold.
pub const MAX_STREAMS: usize = 8;

/// One stream, and the session protecting it.
pub const Entry = @import("stream_set/Entry.zig");

/// Every stream of one direction of one peer.
pub const StreamSet = @import("stream_set/StreamSet.zig");

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc media: stream set, holds audio, video, and a retransmission stream" {
    try std.testing.expect(MAX_STREAMS >= 3);
}

test "zix webrtc media: stream set, a null profile is refused" {
    try std.testing.expectError(
        error.ZixWebrtc_MediaStreamSet_UnsupportedProfile,
        StreamSet.init(.SRTP_NULL_HMAC_SHA1_80, @splat(1), @splat(2)),
    );
}

