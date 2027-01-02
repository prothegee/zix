//! ZIX Webrtc sctp parameter Parameter
//!
//! ### file: src/zix/udp/webrtc/sctp/parameter/Parameter.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One parameter, borrowed from the region it was read out of.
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
const Type = @import("type.zig").Type;
const parameter = @import("../parameter.zig");

// --------------------------------------------------------- //
// Fields:

kind: Type,
/// Everything after the 4-byte header, padding excluded.
value: []const u8,
/// Where this parameter's header starts inside the region.
offset: usize,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: parameter reportable, only unknown types are collected" {
    var buf: [64]u8 = undefined;
    var pos: usize = 0;

    pos += (try parameter.write(buf[pos..], .STATE_COOKIE, "known")).len;
    pos += (try parameter.write(
        buf[pos..],
        @fromBackingInt(@intCast(0x8003)),
        "skip quietly",
    )).len;
    pos += (try parameter.write(
        buf[pos..],
        @fromBackingInt(@intCast(0xC003)),
        "skip loudly",
    )).len;

    const region = buf[0..pos];
    try parameter.validate(region);

    var found: [4]Self = undefined;
    const reportable = parameter.collectReportable(region, &found);

    try std.testing.expectEqual(@as(usize, 1), reportable.len);
    try std.testing.expectEqualStrings("skip loudly", reportable[0].value);
}

test "zix webrtc sctp: parameter reportable, a stop-and-report type is reported" {
    var buf: [64]u8 = undefined;
    var pos: usize = 0;

    pos += (try parameter.write(
        buf[pos..],
        @fromBackingInt(@intCast(0x4001)),
        "stop loudly",
    )).len;
    pos += (try parameter.write(
        buf[pos..],
        @fromBackingInt(@intCast(0xC003)),
        "never seen",
    )).len;

    const region = buf[0..pos];
    try parameter.validate(region);

    var found: [4]Self = undefined;
    const reportable = parameter.collectReportable(region, &found);

    try std.testing.expectEqual(@as(usize, 1), reportable.len);
    try std.testing.expectEqualStrings("stop loudly", reportable[0].value);
}

test "zix webrtc sctp: parameter reportable, the scan stops when caller storage runs out" {
    var buf: [64]u8 = undefined;
    var pos: usize = 0;

    pos += (try parameter.write(buf[pos..], @fromBackingInt(@intCast(0xC003)), "one")).len;
    pos += (try parameter.write(buf[pos..], @fromBackingInt(@intCast(0xC004)), "two")).len;

    const region = buf[0..pos];
    try parameter.validate(region);

    var found: [1]Self = undefined;
    const reportable = parameter.collectReportable(region, &found);

    try std.testing.expectEqual(@as(usize, 1), reportable.len);
    try std.testing.expectEqualStrings("one", reportable[0].value);
}

