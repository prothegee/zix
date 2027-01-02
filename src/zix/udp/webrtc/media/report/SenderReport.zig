//! ZIX Webrtc media report SenderReport
//!
//! ### file: src/zix/udp/webrtc/media/report/SenderReport.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A sender report (RFC 3550 6.4.1).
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
const Blocks = @import("Blocks.zig");
const SenderInfo = @import("SenderInfo.zig");

// --------------------------------------------------------- //
// Fields:

/// Whose stream this describes.
ssrc: u32,
info: SenderInfo,
blocks: Blocks,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testReport(bytes: []const u8) Self {
    return .{
        .ssrc = 0x1234,
        .info = .{
            .ntp = .{
                .seconds = 1,
                .fraction = 2,
            },
            .rtp_timestamp = 3,
            .packet_count = 4,
            .octet_count = 5,
        },
        .blocks = .{ .bytes = bytes },
    };
}

test "zix webrtc media: SenderReport, keeps the sender info of the stream" {
    const report = testReport("");

    try std.testing.expectEqual(@as(u32, 0x1234), report.ssrc);
    try std.testing.expectEqual(@as(u32, 5), report.info.octet_count);
}

test "zix webrtc media: SenderReport, a sender that receives nothing has no block" {
    try std.testing.expect(testReport("").blocks.at(0) == null);
}

