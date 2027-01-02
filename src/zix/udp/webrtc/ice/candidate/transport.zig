//! ZIX Webrtc ice candidate transport
//!
//! ### file: src/zix/udp/webrtc/ice/candidate/transport.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Transport a candidate runs over. WebRTC data channels and media are UDP, TCP candidates exist
//! for the cases where UDP is blocked outright (RFC 6544).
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

// --------------------------------------------------------- //
// Public:

/// Transport a candidate runs over. WebRTC data channels and media are UDP, TCP candidates exist
/// for the cases where UDP is blocked outright (RFC 6544).
pub const Transport = enum { UDP, TCP };

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc ice: Transport, members keep their order" {
    try std.testing.expect(@backingInt(Transport.UDP) < @backingInt(Transport.TCP));
}

test "zix webrtc ice: Transport, an unknown name has no member" {
    try std.testing.expect(std.meta.stringToEnum(Transport, "UDP") == .UDP);
    try std.testing.expect(std.meta.stringToEnum(Transport, "udp") == null);
}

