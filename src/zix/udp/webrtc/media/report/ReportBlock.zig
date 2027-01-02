//! ZIX Webrtc media report ReportBlock
//!
//! ### file: src/zix/udp/webrtc/media/report/ReportBlock.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What one receiver says about one source (RFC 3550 6.4.1).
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
const report = @import("../report.zig");
const rtcp = @import("../rtcp.zig");

// --------------------------------------------------------- //
// Fields:

/// Which source is being reported on.
source: u32,
/// Loss since the last report, as a fraction over 256.
fraction_lost: u8,
/// Expected minus received since the start, which can be negative.
packets_lost: i32,
/// Sequence number plus the count of times it has wrapped.
highest_sequence: u32,
/// Arrival time variance, in the stream's own clock units.
jitter: u32,
/// The middle 32 bits of the last sender report's NTP timestamp, zero if there was none.
last_sender_report: u32,
/// Time since that report, in units of 1/65536 seconds.
delay_since_last_sender_report: u32,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Loss as a fraction of one.
///
/// Return:
/// - f32
pub fn lossFraction(self: Self) f32 {
    return @as(f32, @floatFromInt(self.fraction_lost)) / 256.0;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn firstPacket(compound: []const u8) !rtcp.Packet {
    var walk = try rtcp.begin(compound);

    return walk.next() orelse error.TestUnexpectedResult;
}

test "zix webrtc media: report writeReceiverReport, what was written reads back the same" {
    const blocks = [_]Self{
        .{
            .source = 0x11223344,
            .fraction_lost = 128,
            .packets_lost = -5,
            .highest_sequence = 0x0002000A,
            .jitter = 99,
            .last_sender_report = 0xAABBCCDD,
            .delay_since_last_sender_report = 65536,
        },
        .{
            .source = 0x55667788,
            .fraction_lost = 0,
            .packets_lost = 0,
            .highest_sequence = 1,
            .jitter = 0,
            .last_sender_report = 0,
            .delay_since_last_sender_report = 0,
        },
    };

    var buf: [64]u8 = undefined;
    const written = try report.writeReceiverReport(&buf, 0x0BADF00D, &blocks);
    const parsed = try report.readReceiverReport(try firstPacket(written));

    try std.testing.expectEqual(@as(usize, 56), written.len);
    try std.testing.expectEqual(@as(u32, 0x0BADF00D), parsed.ssrc);
    try std.testing.expectEqual(@as(usize, 2), parsed.blocks.count());
    try std.testing.expectEqual(@as(i32, -5), parsed.blocks.at(0).?.packets_lost);
    try std.testing.expectEqual(@as(u32, 0xAABBCCDD), parsed.blocks.at(0).?.last_sender_report);
    try std.testing.expectEqual(@as(u32, 0x55667788), parsed.blocks.at(1).?.source);
}

test "zix webrtc media: report writeReceiverReport, the limits are refused" {
    var buf: [1024]u8 = undefined;
    const too_many: [report.MAX_BLOCKS + 1]Self = @splat(.{
        .source = 0,
        .fraction_lost = 0,
        .packets_lost = 0,
        .highest_sequence = 0,
        .jitter = 0,
        .last_sender_report = 0,
        .delay_since_last_sender_report = 0,
    });

    try std.testing.expectError(
        error.ZixWebrtc_MediaReport_TooManyBlocks,
        report.writeReceiverReport(&buf, 1, &too_many),
    );
    try std.testing.expectError(
        error.ZixWebrtc_MediaReport_NoSpace,
        report.writeReceiverReport(buf[0..7], 1, &.{}),
    );
}

test "zix webrtc media: report writeReceiverReport, a loss count past the field saturates" {
    const blocks = [_]Self{.{
        .source = 1,
        .fraction_lost = 0,
        .packets_lost = 0x7FFFFFFF,
        .highest_sequence = 0,
        .jitter = 0,
        .last_sender_report = 0,
        .delay_since_last_sender_report = 0,
    }};

    var buf: [64]u8 = undefined;
    const written = try report.writeReceiverReport(&buf, 1, &blocks);
    const parsed = try report.readReceiverReport(try firstPacket(written));

    try std.testing.expectEqual(@as(i32, 0x7FFFFF), parsed.blocks.at(0).?.packets_lost);
}

