//! ZIX Webrtc ice candidate component
//!
//! ### file: src/zix/udp/webrtc/ice/candidate/component.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Which stream of a media description a candidate serves (RFC 8445 4.1.1.1). A data channel and
//! a media stream with RTP and RTCP multiplexed both use component 1 alone.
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

/// Which stream of a media description a candidate serves (RFC 8445 4.1.1.1). A data channel and
/// a media stream with RTP and RTCP multiplexed both use component 1 alone.
pub const Component = enum(u8) {
    RTP = 1,
    RTCP = 2,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc ice: Component, values are the RFC 8445 component ids" {
    try std.testing.expectEqual(@as(u8, 1), @backingInt(Component.RTP));
    try std.testing.expectEqual(@as(u8, 2), @backingInt(Component.RTCP));
}

test "zix webrtc ice: Component, 0 and 3 are not components" {
    try std.testing.expect(std.enums.fromInt(Component, 0) == null);
    try std.testing.expect(std.enums.fromInt(Component, 3) == null);
}

