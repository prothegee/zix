//! ZIX Webrtc media stream set Entry
//!
//! ### file: src/zix/udp/webrtc/media/stream_set/Entry.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One stream, and the session protecting it.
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
const srtp = @import("../srtp.zig");

// --------------------------------------------------------- //
// Fields:

ssrc: u32,
session: srtp.Session,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc media: stream Entry, a session belongs to one stream" {
    const entry: Self = .{
        .ssrc = 0x1111,
        .session = try srtp.Session.init(
            .SRTP_AES128_CM_HMAC_SHA1_80,
            @splat(1),
            @splat(2),
        ),
    };

    try std.testing.expectEqual(@as(u32, 0x1111), entry.ssrc);
    try std.testing.expectEqual(@as(usize, 10), entry.session.overhead());
}

test "zix webrtc media: stream Entry, stream identifier 0 is allowed" {
    const entry: Self = .{
        .ssrc = 0,
        .session = try srtp.Session.init(
            .SRTP_AES128_CM_HMAC_SHA1_32,
            @splat(1),
            @splat(2),
        ),
    };

    try std.testing.expectEqual(@as(u32, 0), entry.ssrc);
}

