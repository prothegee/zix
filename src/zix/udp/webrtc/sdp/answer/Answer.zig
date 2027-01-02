//! ZIX Webrtc sdp answer Answer
//!
//! ### file: src/zix/udp/webrtc/sdp/answer/Answer.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The answer, and everything the layers under it need out of the exchange.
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
const fingerprint = @import("../fingerprint.zig");
const setup_mod = @import("../setup.zig");
const stream_id = @import("../../datachannel/stream_id.zig");

// --------------------------------------------------------- //
// Fields:

/// The answer text, borrowing the caller's output buffer.
text: []const u8,
/// The role this endpoint took, which is always passive.
setup: setup_mod.Role,
/// Which half of the data channel identifier space that leaves this endpoint.
stream_role: stream_id.Role,
/// How many sections the answer carries, which is always how many the offer had.
section_count: usize,
/// How many of those carry media rather than refusing it.
carried_media_count: usize,
/// The certificate hash the peer's DTLS handshake has to match.
peer_fingerprint: fingerprint.Fingerprint,
/// The peer's ICE username fragment, borrowed from the offer.
peer_ice_ufrag: []const u8,
/// The peer's ICE password, borrowed from the offer.
peer_ice_pwd: []const u8,
/// The SCTP port the peer will use.
peer_sctp_port: u16,
/// The largest message the peer will take, or zero for any size.
peer_max_message_size: u32,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testAnswer(max_message_size: u32) Self {
    return .{
        .text = "v=0\r\n",
        .setup = .PASSIVE,
        .stream_role = .DTLS_SERVER,
        .section_count = 1,
        .carried_media_count = 0,
        .peer_fingerprint = .{
            .function = .SHA_256,
            .digest = @splat(0),
            .len = 32,
        },
        .peer_ice_ufrag = "peer",
        .peer_ice_pwd = "peerpasswordbbbbbbbbbb",
        .peer_sctp_port = 5000,
        .peer_max_message_size = max_message_size,
    };
}

test "zix webrtc sdp: Answer, a passive endpoint is the dtls server" {
    const answer = testAnswer(262144);

    try std.testing.expectEqual(setup_mod.Role.PASSIVE, answer.setup);
    try std.testing.expectEqual(stream_id.Role.DTLS_SERVER, answer.stream_role);
}

test "zix webrtc sdp: Answer, a message size of 0 means any size" {
    try std.testing.expectEqual(@as(u32, 0), testAnswer(0).peer_max_message_size);
}

