//! ZIX Webrtc sctp congestion
//!
//! ### file: src/zix/udp/webrtc/sctp/congestion.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! SCTP congestion control (RFC 9260 7.2).
//!
//! ### note:
//!
//! - This is per association, not per stream. One slow channel and one fast channel share the
//!   same window, which is exactly why a large message on one data channel delays the next
//!   message on another.
//! - The window grows only while it is FULLY USED. Acknowledging a trickle of data must not
//!   raise a limit that was never reached, or an idle association would drift up to an
//!   enormous window and then burst.
//! - Loss halves the window, a timeout drops it to one packet. The difference is what a sender
//!   learned: gap reports mean packets are still getting through, silence means nothing is.
//! - The initial window uses the IPv4 constant from RFC 9260 7.2.1. Under DTLS the SCTP layer
//!   cannot see the address family (RFC 8261 6.1), and the IPv6 constant differs by 60 bytes,
//!   which is under one percent of the value either way.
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

/// Ceiling on the initial window, from RFC 9260 7.2.1 for an IPv4 peer.
pub const INITIAL_WINDOW_CEILING: usize = 4404;

/// Floor the window is never reduced below, as a multiple of the path maximum.
pub const REDUCED_WINDOW_PACKETS: usize = 4;

/// Setup for one association's window.
pub const Config = @import("congestion/Config.zig");

/// One association's congestion state.
pub const Window = @import("congestion/Window.zig");

/// Which growth rule is in force.
pub const Phase = @import("congestion/phase.zig").Phase;

/// The window an association starts with (RFC 9260 7.2.1).
///
/// Param:
/// path_max_bytes - usize
///
/// Return:
/// - usize
pub fn initialWindow(path_max_bytes: usize) usize {
    return @min(4 * path_max_bytes, @max(2 * path_max_bytes, INITIAL_WINDOW_CEILING));
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: congestion init, the starting window follows the RFC formula" {
    // min(4 * 1200, max(2 * 1200, 4404)) = min(4800, 4404) = 4404.
    try std.testing.expectEqual(@as(usize, 4404), initialWindow(1200));

    // A large path maximum makes the 4404 floor irrelevant, so two packets wins the inner max
    // and four packets loses the outer min.
    try std.testing.expectEqual(@as(usize, 8000), initialWindow(4000));

    // A small one makes four packets the whole answer.
    try std.testing.expectEqual(@as(usize, 2000), initialWindow(500));
}

