//! ZIX Webrtc media report Blocks
//!
//! ### file: src/zix/udp/webrtc/media/report/Blocks.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The report block list both report kinds end with.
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
const ReportBlock = @import("ReportBlock.zig");
const report = @import("../report.zig");

// --------------------------------------------------------- //
// Fields:

/// The raw bytes, REPORT_BLOCK_LEN per entry.
bytes: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// Read a 24-bit two's complement value.
fn readSigned24(from: *const [3]u8) i32 {
    const raw = (@as(u32, from[0]) << 16) | (@as(u32, from[1]) << 8) | @as(u32, from[2]);

    if (raw & 0x800000 != 0) return @as(i32, @bitCast(raw | 0xFF000000));

    return @intCast(raw);
}

// --------------------------------------------------------- //
// Public:

/// How many blocks there are.
///
/// Return:
/// - usize
pub fn count(self: Self) usize {
    return self.bytes.len / report.REPORT_BLOCK_LEN;
}

/// One block by position.
///
/// Param:
/// index - usize
///
/// Return:
/// - ?ReportBlock
pub fn at(self: Self, index: usize) ?ReportBlock {
    if (index >= self.count()) return null;

    const from = self.bytes[index * report.REPORT_BLOCK_LEN ..][0..report.REPORT_BLOCK_LEN];

    return .{
        .source = std.mem.readInt(u32, from[0..4], .big),
        .fraction_lost = from[4],
        .packets_lost = readSigned24(from[5..8]),
        .highest_sequence = std.mem.readInt(u32, from[8..12], .big),
        .jitter = std.mem.readInt(u32, from[12..16], .big),
        .last_sender_report = std.mem.readInt(u32, from[16..20], .big),
        .delay_since_last_sender_report = std.mem.readInt(u32, from[20..24], .big),
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc media: report Blocks, reads each block by position" {
    var bytes: [2 * report.REPORT_BLOCK_LEN]u8 = @splat(0);
    bytes[3] = 1;
    bytes[report.REPORT_BLOCK_LEN + 3] = 2;
    const blocks: Self = .{ .bytes = &bytes };

    try std.testing.expectEqual(@as(usize, 2), blocks.count());
    try std.testing.expectEqual(@as(u32, 1), blocks.at(0).?.source);
    try std.testing.expectEqual(@as(u32, 2), blocks.at(1).?.source);
    try std.testing.expect(blocks.at(2) == null);
}

test "zix webrtc media: report Blocks, a negative loss count keeps its sign" {
    var bytes: [report.REPORT_BLOCK_LEN]u8 = @splat(0);
    @memset(bytes[5..8], 0xFF);
    const blocks: Self = .{ .bytes = &bytes };

    try std.testing.expectEqual(@as(i32, -1), blocks.at(0).?.packets_lost);
}

test "zix webrtc media: report Blocks, readSigned24 holds both ends of the range" {
    try std.testing.expectEqual(@as(i32, 8_388_607), readSigned24(&.{ 0x7F, 0xFF, 0xFF }));
    try std.testing.expectEqual(@as(i32, -8_388_608), readSigned24(&.{ 0x80, 0x00, 0x00 }));
}

test "zix webrtc media: report Blocks, no bytes means no block" {
    const blocks: Self = .{ .bytes = "" };

    try std.testing.expectEqual(@as(usize, 0), blocks.count());
    try std.testing.expect(blocks.at(0) == null);
}

