//! ZIX Webrtc sdp fmtp Fmtp
//!
//! ### file: src/zix/udp/webrtc/sdp/fmtp/Fmtp.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One payload type's settings.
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
const fmtp = @import("../fmtp.zig");

// --------------------------------------------------------- //
// Fields:

payload_type: u7,
/// Everything after the space, as the peer wrote it.
parameters: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sdp: fmtp valueLen, the estimate covers what was written" {
    const entry = Self{
        .payload_type = 111,
        .parameters = "minptime=10",
    };

    var buf: [64]u8 = undefined;
    const written = try fmtp.write(&buf, entry);

    try std.testing.expect(fmtp.valueLen(entry) >= written.len);
}

