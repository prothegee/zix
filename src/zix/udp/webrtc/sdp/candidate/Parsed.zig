//! ZIX Webrtc sdp candidate Parsed
//!
//! ### file: src/zix/udp/webrtc/sdp/candidate/Parsed.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One candidate as it was written, borrowed from the description it came from.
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
const ice = @import("../../ice/candidate.zig");

// --------------------------------------------------------- //
// Fields:

foundation: []const u8,
component: ice.Component,
transport: ice.Transport,
priority: u32,
/// The address text, which is an IP address and never a host name.
address: []const u8,
port: u16,
kind: ice.Type,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const candidate = @import("../candidate.zig");

test "zix webrtc sdp: candidate Parsed, keeps every field of a host candidate" {
    const parsed: Self = try candidate.read("1 1 udp 2130706431 192.0.2.1 9083 typ host");

    try std.testing.expectEqualStrings("1", parsed.foundation);
    try std.testing.expectEqual(ice.Component.RTP, parsed.component);
    try std.testing.expectEqual(ice.Transport.UDP, parsed.transport);
    try std.testing.expectEqual(@as(u32, 2130706431), parsed.priority);
    try std.testing.expectEqual(@as(u16, 9083), parsed.port);
    try std.testing.expectEqual(ice.Type.HOST, parsed.kind);
}

test "zix webrtc sdp: candidate Parsed, port 65535 is kept" {
    const parsed: Self = try candidate.read("1 1 udp 1 192.0.2.1 65535 typ host");

    try std.testing.expectEqual(@as(u16, 65535), parsed.port);
}

