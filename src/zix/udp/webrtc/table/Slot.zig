//! ZIX Webrtc table Slot
//!
//! ### file: src/zix/udp/webrtc/table/Slot.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One slot, either holding a peer or free.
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
const connection = @import("../connection.zig");

const IpAddress = std.Io.net.IpAddress;

// --------------------------------------------------------- //
// Fields:

address: IpAddress,
peer: ?*connection.Connection,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc: Slot, a free slot has no peer" {
    const slot: Self = .{
        .address = try IpAddress.parse("127.0.0.1", 0),
        .peer = null,
    };

    try std.testing.expect(slot.peer == null);
}

test "zix webrtc: Slot, an ipv6 peer fits" {
    const slot: Self = .{
        .address = try IpAddress.parse("::1", 65535),
        .peer = null,
    };

    try std.testing.expectEqual(@as(u16, 65535), slot.address.getPort());
}

