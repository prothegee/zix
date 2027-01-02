//! ZIX Webrtc timer
//!
//! ### file: src/zix/udp/webrtc/timer.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! WebRTC deadline set: the timers one peer runs on.
//!
//! ### note:
//!
//! - This is why WebRTC is its own engine rather than a handler over the raw UDP path. Three of
//!   these four fire into silence: a DTLS flight is retransmitted when nothing comes back
//!   (RFC 6347 4.2.4.1), an SCTP chunk the same (RFC 9260 6.3), and consent expires while the
//!   peer says nothing at all (RFC 7675 5.1). A handler that only runs when a datagram arrives
//!   cannot do any of them.
//! - `takeExpired` disarms what it hands back. A caller that acts on a deadline and re-arms it
//!   is the normal path, and one that acts and does not re-arm has a deadline that fires once,
//!   which is what IDLE wants.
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

/// How many deadlines a peer holds. Kept as a constant rather than derived, because the two Zig
/// versions this project builds on do not agree on enum reflection.
pub const COUNT: usize = 4;

/// The deadlines one peer runs on.
pub const Deadlines = @import("timer/Deadlines.zig");

/// The deadlines one peer can have outstanding.
pub const Kind = @import("timer/kind.zig").Kind;

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc: timer, COUNT matches the number of kinds" {
    try std.testing.expectEqual(@as(usize, @backingInt(Kind.IDLE)) + 1, COUNT);
}

test "zix webrtc: timer, a new set has no deadline" {
    const deadlines: Deadlines = .{};

    try std.testing.expect(deadlines.earliest() == null);
}

