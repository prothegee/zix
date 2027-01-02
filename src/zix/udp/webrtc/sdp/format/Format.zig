//! ZIX Webrtc sdp format Format
//!
//! ### file: src/zix/udp/webrtc/sdp/format/Format.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One payload type and everything the section says about it.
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
const rtpmap = @import("../rtpmap.zig");

// --------------------------------------------------------- //
// Fields:

payload_type: u7,
/// The `a=rtpmap` value as written, absent when the type describes itself (RFC 3551).
rtpmap_value: ?[]const u8,
/// The same value parsed, absent for the same reason.
mapping: ?rtpmap.RtpMap,
/// The `a=fmtp` value as written, absent when the section carried none.
fmtp_value: ?[]const u8,
/// Whether the peer offered a generic retransmission request for this type.
offers_nack: bool,
/// Whether the peer offered a keyframe request for this type.
offers_nack_pli: bool,
/// Whether this is a retransmission stream rather than a codec.
is_retransmission: bool,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// The encoding name, when the section named one.
///
/// Return:
/// - ?[]const u8
pub fn encoding(self: Self) ?[]const u8 {
    const mapping = self.mapping orelse return null;

    return mapping.encoding;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testFormat(mapping: ?rtpmap.RtpMap) Self {
    return .{
        .payload_type = 96,
        .rtpmap_value = null,
        .mapping = mapping,
        .fmtp_value = null,
        .offers_nack = false,
        .offers_nack_pli = false,
        .is_retransmission = false,
    };
}

test "zix webrtc sdp: Format, encoding is the name of the mapping" {
    try std.testing.expectEqualStrings(
        "VP8",
        testFormat(try rtpmap.read("96 VP8/90000")).encoding().?,
    );
}

test "zix webrtc sdp: Format, a static payload type has no encoding" {
    try std.testing.expect(testFormat(null).encoding() == null);
}

