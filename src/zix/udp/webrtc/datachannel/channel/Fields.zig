//! ZIX Webrtc datachannel channel Fields
//!
//! ### file: src/zix/udp/webrtc/datachannel/channel/Fields.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What a channel is built from.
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
const Options = @import("Options.zig");
const dcep = @import("../dcep.zig");

// --------------------------------------------------------- //
// Fields:

stream_identifier: u16,
options: Options = .{},
priority: u16 = @backingInt(dcep.Priority.NORMAL),
/// Copied, so the caller's buffer may be reused.
label: []const u8 = "",
/// Copied, so the caller's buffer may be reused.
protocol: []const u8 = "",
/// Whether this endpoint sent the DATA_CHANNEL_OPEN.
opener: bool,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc datachannel: Fields, the default channel is ordered with normal priority" {
    const fields: Self = .{
        .stream_identifier = 0,
        .opener = true,
    };

    try std.testing.expectEqual(@as(u16, @backingInt(dcep.Priority.NORMAL)), fields.priority);
    try std.testing.expectEqual(@as(usize, 0), fields.label.len);
    try std.testing.expect(fields.opener);
}

test "zix webrtc datachannel: Fields, the highest usable stream identifier is kept" {
    const fields: Self = .{
        .stream_identifier = 65534,
        .opener = false,
        .label = "chat",
    };

    try std.testing.expectEqual(@as(u16, 65534), fields.stream_identifier);
    try std.testing.expectEqualStrings("chat", fields.label);
}

