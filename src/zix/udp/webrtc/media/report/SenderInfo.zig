//! ZIX Webrtc media report SenderInfo
//!
//! ### file: src/zix/udp/webrtc/media/report/SenderInfo.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What a sender says about its own stream (RFC 3550 6.4.1).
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
const NtpTimestamp = @import("NtpTimestamp.zig");

// --------------------------------------------------------- //
// Fields:

ntp: NtpTimestamp,
/// The same instant as the NTP timestamp, in the stream's own clock.
rtp_timestamp: u32,
packet_count: u32,
octet_count: u32,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc media: SenderInfo, keeps the two clocks apart" {
    const info: Self = .{
        .ntp = .{
            .seconds = 10,
            .fraction = 0,
        },
        .rtp_timestamp = 90_000,
        .packet_count = 1,
        .octet_count = 2,
    };

    try std.testing.expectEqual(@as(u32, 10), info.ntp.seconds);
    try std.testing.expectEqual(@as(u32, 90_000), info.rtp_timestamp);
}

test "zix webrtc media: SenderInfo, full counters are kept" {
    const info: Self = .{
        .ntp = .{
            .seconds = 0,
            .fraction = 0,
        },
        .rtp_timestamp = 0,
        .packet_count = std.math.maxInt(u32),
        .octet_count = std.math.maxInt(u32),
    };

    try std.testing.expectEqual(info.packet_count, info.octet_count);
}

