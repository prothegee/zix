//! ZIX Webrtc ice candidate Candidate
//!
//! ### file: src/zix/udp/webrtc/ice/candidate/Candidate.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One transport address a peer offers.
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
const Component = @import("component.zig").Component;
const Transport = @import("transport.zig").Transport;
const Type = @import("type.zig").Type;
const candidate_mod = @import("../candidate.zig");

const IpAddress = std.Io.net.IpAddress;

// --------------------------------------------------------- //
// Fields:

kind: Type,
transport: Transport,
component: Component,
/// The address a peer sends to.
address: IpAddress,
/// The local address packets leave from, equal to address for a host candidate.
base: IpAddress,
/// The address this one was derived from, for a reflexive or relayed candidate. Diagnostic
/// only, ICE never sends to it.
related: ?IpAddress = null,
priority: u32,

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// Whether two addresses name the same host, ignoring the port.
fn sameHost(left: IpAddress, right: IpAddress) bool {
    return switch (left) {
        .ip4 => |addr| switch (right) {
            .ip4 => |other| std.mem.eql(u8, &addr.bytes, &other.bytes),
            .ip6 => false,
        },
        .ip6 => |addr| switch (right) {
            .ip4 => false,
            .ip6 => |other| std.mem.eql(u8, &addr.bytes, &other.bytes),
        },
    };
}

// --------------------------------------------------------- //
// Public:

/// Build a host candidate, the only kind an ice-lite agent has.
///
/// Param:
/// address - std.Io.net.IpAddress (the address the peer is reachable at)
/// component - Component
/// local_preference - u16 (which of this peer's own addresses to prefer, use
///                    SINGLE_ADDRESS_PREFERENCE when there is only one)
///
/// Return:
/// - Candidate
pub fn host(address: IpAddress, component: Component, local_preference: u16) Self {
    return .{
        .kind = .HOST,
        .transport = .UDP,
        .component = component,
        .address = address,
        .base = address,
        .priority = candidate_mod.priorityOf(.HOST, local_preference, component),
    };
}

/// Whether two candidates would share a foundation: same type, same base address, same
/// transport (RFC 8445 5.1.1.3).
///
/// Note:
/// - The base address is compared without its port, because two candidates on the same
///   interface are the same path however many ports they use.
pub fn sharesFoundation(self: Self, other: Self) bool {
    if (self.kind != other.kind) return false;
    if (self.transport != other.transport) return false;

    return sameHost(self.base, other.base);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const TEST_ADDRESS: IpAddress = .{ .ip4 = .{
    .bytes = .{ 192, 0, 2, 1 },
    .port = 8998,
} };

test "zix webrtc ice: candidate host, the base is the candidate itself" {
    const candidate = Self.host(TEST_ADDRESS, .RTP, candidate_mod.SINGLE_ADDRESS_PREFERENCE);

    try std.testing.expectEqual(Type.HOST, candidate.kind);
    try std.testing.expectEqual(Transport.UDP, candidate.transport);
    try std.testing.expectEqual(Component.RTP, candidate.component);
    try std.testing.expectEqual(@as(?IpAddress, null), candidate.related);
    try std.testing.expectEqualSlices(u8, &TEST_ADDRESS.ip4.bytes, &candidate.base.ip4.bytes);
    try std.testing.expectEqual(TEST_ADDRESS.ip4.port, candidate.base.ip4.port);
    try std.testing.expectEqual(
        candidate_mod.priorityOf(.HOST, candidate_mod.SINGLE_ADDRESS_PREFERENCE, .RTP),
        candidate.priority,
    );
}

test "zix webrtc ice: candidate foundation, same type base and transport share it" {
    const first = Self.host(TEST_ADDRESS, .RTP, candidate_mod.SINGLE_ADDRESS_PREFERENCE);

    // Same interface, another port: same path, so the same foundation.
    var second = first;
    second.address = .{ .ip4 = .{
        .bytes = .{ 192, 0, 2, 1 },
        .port = 9099,
    } };
    second.base = second.address;

    var first_buf: [candidate_mod.MAX_FOUNDATION_LEN]u8 = undefined;
    var second_buf: [candidate_mod.MAX_FOUNDATION_LEN]u8 = undefined;

    try std.testing.expect(first.sharesFoundation(second));
    try std.testing.expectEqualStrings(
        try candidate_mod.writeFoundation(&first_buf, first),
        try candidate_mod.writeFoundation(&second_buf, second),
    );
}

test "zix webrtc ice: candidate foundation, a different type base or transport separates it" {
    const base = Self.host(TEST_ADDRESS, .RTP, candidate_mod.SINGLE_ADDRESS_PREFERENCE);

    var other_type = base;
    other_type.kind = .SERVER_REFLEXIVE;

    var other_transport = base;
    other_transport.transport = .TCP;

    var other_base = base;
    other_base.base = .{ .ip4 = .{
        .bytes = .{ 198, 51, 100, 7 },
        .port = 8998,
    } };

    var other_family = base;
    other_family.base = .{ .ip6 = .{
        .bytes = @splat(0),
        .port = 8998,
    } };

    var left: [candidate_mod.MAX_FOUNDATION_LEN]u8 = undefined;
    var right: [candidate_mod.MAX_FOUNDATION_LEN]u8 = undefined;
    const reference = try candidate_mod.writeFoundation(&left, base);

    for ([_]Self{ other_type, other_transport, other_base, other_family }) |candidate| {
        try std.testing.expect(!base.sharesFoundation(candidate));
        try std.testing.expect(
            !std.mem.eql(u8, reference, try candidate_mod.writeFoundation(&right, candidate)),
        );
    }
}

test "zix webrtc ice: candidate foundation, the value is ice-chars and fits the published cap" {
    const candidate = Self.host(TEST_ADDRESS, .RTP, candidate_mod.SINGLE_ADDRESS_PREFERENCE);

    var buf: [candidate_mod.MAX_FOUNDATION_LEN]u8 = undefined;
    const foundation = try candidate_mod.writeFoundation(&buf, candidate);

    try std.testing.expect(foundation.len > 0);
    try std.testing.expect(foundation.len <= candidate_mod.MAX_FOUNDATION_LEN);

    for (foundation) |char| try std.testing.expect(char >= '0' and char <= '9');

    var too_small: [candidate_mod.MAX_FOUNDATION_LEN]u8 = undefined;
    try std.testing.expectError(
        error.ZixWebrtc_IceCandidate_NoSpace,
        candidate_mod.writeFoundation(too_small[0 .. foundation.len - 1], candidate),
    );
}

