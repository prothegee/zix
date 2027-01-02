//! ZIX Webrtc sdp media offer MediaOffer
//!
//! ### file: src/zix/udp/webrtc/sdp/media_offer/MediaOffer.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One offered media section, read down to what an answer needs.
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
const Kind = @import("kind.zig").Kind;
const direction_mod = @import("../direction.zig");
const format = @import("../format.zig");
const media = @import("../media.zig");
const session = @import("../session.zig");

// --------------------------------------------------------- //
// Fields:

/// The section, borrowed.
section: session.Section,
/// The section's `m=` line.
media_line: media.Media,
kind: Kind,
/// The section's identification tag, which an answer echoes back.
mid: ?[]const u8,
/// Which way the peer says media flows.
direction: direction_mod.Direction,
/// Whether the peer will share one port between RTP and RTCP.
rtcp_mux: bool,
/// Whether the peer refused the section itself, by offering port zero.
rejected: bool,
/// Every payload type the section lists.
formats: format.List,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Whether zix can carry this section at all.
///
/// Note:
/// - Three ways a section is uncarryable: the peer already refused it, it will not share a
///   port, or it lists nothing but retransmission streams.
///
/// Return:
/// - bool
pub fn isCarryable(self: *const Self) bool {
    if (self.rejected) return false;
    if (!self.rtcp_mux) return false;

    return self.formats.codecCount() > 0;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const media_offer = @import("../media_offer.zig");

const TEST_SECTION = "m=audio 9 UDP/TLS/RTP/SAVPF 111\r\n" ++
    "a=rtpmap:111 opus/48000/2\r\n" ++
    "a=rtcp-mux\r\n";

fn testOffer(text: []const u8) !Self {
    const end = std.mem.indexOf(u8, text, "\r\n").?;

    return media_offer.read(.{
        .text = text,
        .session = "",
    }, .{
        .media_value = text[2..end],
        .text = text,
    });
}

test "zix webrtc sdp: MediaOffer, a muxed codec section is carryable" {
    const offer = try testOffer(TEST_SECTION);

    try std.testing.expectEqual(Kind.AUDIO, offer.kind);
    try std.testing.expect(offer.isCarryable());
}

test "zix webrtc sdp: MediaOffer, each missing part makes it uncarryable" {
    var rejected = try testOffer(TEST_SECTION);
    rejected.rejected = true;

    var split_ports = try testOffer(TEST_SECTION);
    split_ports.rtcp_mux = false;

    var no_codec = try testOffer(TEST_SECTION);
    no_codec.formats.len = 0;

    try std.testing.expect(!rejected.isCarryable());
    try std.testing.expect(!split_ports.isCarryable());
    try std.testing.expect(!no_codec.isCarryable());
}

