//! ZIX Webrtc sdp rtpmap RtpMap
//!
//! ### file: src/zix/udp/webrtc/sdp/rtpmap/RtpMap.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What one payload type number means.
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
/// The encoding name as written, never interpreted here.
encoding: []const u8,
clock_rate: u32,
/// The channel count for audio, absent for video.
parameters: ?[]const u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sdp: rtpmap valueLen, the estimate covers what was written" {
    const entry = Self{
        .payload_type = 111,
        .encoding = "opus",
        .clock_rate = 48000,
        .parameters = "2",
    };

    var buf: [rtpmap.MAX_VALUE_LEN]u8 = undefined;
    const written = try rtpmap.write(&buf, entry);

    try std.testing.expect(rtpmap.valueLen(entry) >= written.len);
}

