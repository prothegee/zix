//! ZIX Webrtc sdp address family
//!
//! ### file: src/zix/udp/webrtc/sdp/address/family.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Which kind of address is being spelled.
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
const address = @import("../address.zig");

const IpAddress = std.Io.net.IpAddress;

// --------------------------------------------------------- //
// Public:

/// Which kind of address is being spelled.
pub const Family = enum {
    IP4,
    IP6,

    /// The address type as it appears in a description.
    ///
    /// Return:
    /// - []const u8
    pub fn name(self: Family) []const u8 {
        return switch (self) {
            .IP4 => "IP4",
            .IP6 => "IP6",
        };
    }
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

/// Build an IPv6 address out of eight groups, for the tests below.
fn ip6(groups: [8]u16) IpAddress {
    var bytes: [16]u8 = undefined;
    for (groups, 0..) |group, index| std.mem.writeInt(
        u16,
        bytes[index * 2 ..][0..2],
        group,
        .big,
    );

    return .{ .ip6 = .{
        .bytes = bytes,
        .port = 0,
    } };
}

test "zix webrtc sdp: address readConnection, the three fields come back" {
    const parsed = try address.readConnection("IN IP4 192.0.2.3");

    try std.testing.expectEqual(Family.IP4, parsed.family);
    try std.testing.expectEqualStrings("192.0.2.3", parsed.address);
}

test "zix webrtc sdp: address readConnection, IPv6 is read the same way" {
    const parsed = try address.readConnection("IN IP6 2001:db8::a8fd");

    try std.testing.expectEqual(Family.IP6, parsed.family);
    try std.testing.expectEqualStrings("2001:db8::a8fd", parsed.address);
}

test "zix webrtc sdp: address familyOf, the union tag decides" {
    const four: IpAddress = .{ .ip4 = .{
        .bytes = .{ 192, 0, 2, 1 },
        .port = 0,
    } };

    try std.testing.expectEqual(Family.IP4, address.familyOf(four));
    try std.testing.expectEqual(Family.IP6, address.familyOf(ip6(@splat(0))));
}

