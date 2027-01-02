//! ZIX Webrtc media report ReceiverReport
//!
//! ### file: src/zix/udp/webrtc/media/report/ReceiverReport.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A receiver report (RFC 3550 6.4.2).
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

// --------------------------------------------------------- //
// Fields:

/// Who is doing the reporting.
ssrc: u32,
blocks: Blocks,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc media: ReceiverReport, names the reporter" {
    const report: Self = .{
        .ssrc = 0xABCD,
        .blocks = .{ .bytes = "" },
    };

    try std.testing.expectEqual(@as(u32, 0xABCD), report.ssrc);
}

test "zix webrtc media: ReceiverReport, an empty report has no block" {
    const report: Self = .{
        .ssrc = 0,
        .blocks = .{ .bytes = "" },
    };

    try std.testing.expectEqual(@as(usize, 0), report.blocks.count());
}

