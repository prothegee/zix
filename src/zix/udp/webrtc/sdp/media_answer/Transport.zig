//! ZIX Webrtc sdp media answer Transport
//!
//! ### file: src/zix/udp/webrtc/sdp/media_answer/Transport.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The transport facts every section repeats.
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
const fingerprint_mod = @import("../fingerprint.zig");
const setup_mod = @import("../setup.zig");

const IpAddress = std.Io.net.IpAddress;

// --------------------------------------------------------- //
// Fields:

/// Where this endpoint listens.
address: IpAddress,
/// This endpoint's ICE username fragment.
ice_ufrag: []const u8,
/// This endpoint's ICE password.
ice_pwd: []const u8,
/// The hash of the certificate this endpoint presents.
fingerprint: fingerprint_mod.Fingerprint,
/// The DTLS role this endpoint took.
setup: setup_mod.Role,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testTransport(ip: []const u8, port: u16) !Self {
    return .{
        .address = try IpAddress.parse(ip, port),
        .ice_ufrag = "zixL",
        .ice_pwd = "zixlocalpasswordaaaaaa",
        .fingerprint = fingerprint_mod.compute("der", .SHA_256),
        .setup = .PASSIVE,
    };
}

test "zix webrtc sdp: answer Transport, keeps the listen address" {
    const transport = try testTransport("192.0.2.1", 9083);

    try std.testing.expectEqual(@as(u16, 9083), transport.address.getPort());
    try std.testing.expectEqual(setup_mod.Role.PASSIVE, transport.setup);
}

test "zix webrtc sdp: answer Transport, an ipv6 address is allowed" {
    const transport = try testTransport("2001:db8::1", 65535);

    try std.testing.expect(transport.address == .ip6);
}

