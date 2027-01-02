//! ZIX Webrtc sctp cookie Contents
//!
//! ### file: src/zix/udp/webrtc/sctp/cookie/Contents.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Everything the responder has to remember between the INIT and the COOKIE ECHO.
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
const initiation = @import("../init.zig");

// --------------------------------------------------------- //
// Fields:

/// This endpoint's SCTP port.
local_port: u16,
/// The peer's SCTP port.
peer_port: u16,
/// What the peer asked for in its INIT.
peer: initiation.Fixed,
/// What this endpoint answered with in its INIT ACK.
local: initiation.Fixed,
/// Whether the peer announced partial reliability.
peer_forward_tsn: bool = false,
/// Whether the peer announced stream reset.
peer_reconfig: bool = false,
/// When the cookie was minted, on the caller's monotonic millisecond clock.
issued_ms: u64,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const TEST_FIXED: initiation.Fixed = .{
    .initiate_tag = 1,
    .advertised_rwnd = 65536,
    .outbound_streams = 1,
    .inbound_streams = 1,
    .initial_tsn = 1,
};

test "zix webrtc sctp: cookie Contents, no extension is announced by default" {
    const contents: Self = .{
        .local_port = 5000,
        .peer_port = 5000,
        .peer = TEST_FIXED,
        .local = TEST_FIXED,
        .issued_ms = 0,
    };

    try std.testing.expect(!contents.peer_forward_tsn);
    try std.testing.expect(!contents.peer_reconfig);
}

test "zix webrtc sctp: cookie Contents, survives a sign and verify" {
    const cookie = @import("../cookie.zig");
    const signer = cookie.Signer.init(@splat(5));
    var buf: [cookie.COOKIE_LEN]u8 = undefined;
    const contents: Self = .{
        .local_port = 1,
        .peer_port = 65535,
        .peer = TEST_FIXED,
        .local = TEST_FIXED,
        .peer_forward_tsn = true,
        .issued_ms = 10,
    };
    const signed = try signer.sign(contents, &buf);

    try std.testing.expectEqual(contents, signer.verify(signed, 10).VALID);
}

