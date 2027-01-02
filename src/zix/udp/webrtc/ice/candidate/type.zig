//! ZIX Webrtc ice candidate type
//!
//! ### file: src/zix/udp/webrtc/ice/candidate/type.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! How a candidate was learned, which is what its type preference is drawn from.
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
const candidate = @import("../candidate.zig");

// --------------------------------------------------------- //
// Public:

/// How a candidate was learned, which is what its type preference is drawn from.
pub const Type = enum {
    /// An address the peer holds directly on one of its own interfaces.
    HOST,
    /// An address a STUN server reported back, seen through a NAT.
    SERVER_REFLEXIVE,
    /// An address learned from a connectivity check arriving from an unexpected source.
    PEER_REFLEXIVE,
    /// An address allocated on a TURN relay.
    RELAYED,

    /// Recommended type preference (RFC 8445 5.1.2.2), highest for the paths with the fewest
    /// hops. Direct beats reflexive, and anything beats a relay.
    pub fn preference(self: Type) u8 {
        return switch (self) {
            .HOST => 126,
            .PEER_REFLEXIVE => 110,
            .SERVER_REFLEXIVE => 100,
            .RELAYED => 0,
        };
    }
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc ice: candidate type, the recommended preferences are ordered by directness" {
    try std.testing.expectEqual(@as(u8, 126), Type.HOST.preference());
    try std.testing.expectEqual(@as(u8, 110), Type.PEER_REFLEXIVE.preference());
    try std.testing.expectEqual(@as(u8, 100), Type.SERVER_REFLEXIVE.preference());
    try std.testing.expectEqual(@as(u8, 0), Type.RELAYED.preference());

    try std.testing.expect(Type.HOST.preference() <= candidate.MAX_TYPE_PREFERENCE);
}

