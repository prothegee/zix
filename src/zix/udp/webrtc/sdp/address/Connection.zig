//! ZIX Webrtc sdp address Connection
//!
//! ### file: src/zix/udp/webrtc/sdp/address/Connection.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One "c=" line, borrowed from the description it came from.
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
const Family = @import("family.zig").Family;

// --------------------------------------------------------- //
// Fields:

family: Family,
/// The address text, which may be a host name.
address: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sdp: sdp Connection, keeps an ip address with its family" {
    const connection: Self = .{
        .family = .IP4,
        .address = "192.0.2.1",
    };

    try std.testing.expectEqual(Family.IP4, connection.family);
    try std.testing.expectEqualStrings("192.0.2.1", connection.address);
}

test "zix webrtc sdp: sdp Connection, a host name is allowed" {
    const connection: Self = .{
        .family = .IP6,
        .address = "host.example",
    };

    try std.testing.expectEqualStrings("host.example", connection.address);
}

