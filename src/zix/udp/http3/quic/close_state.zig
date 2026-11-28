//! ZIX Http3 quic close state
//!
//! ### file: src/zix/udp/http3/quic/close_state.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The connection termination states (RFC 9000 10.2).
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

/// Sending CONNECTION_CLOSE enters closing, receiving it enters draining, both end
/// closed.
pub const CloseState = enum {
    open,
    closing,
    draining,
    closed,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: close state, has the four RFC 9000 10.2 states" {
    try std.testing.expectEqual(@as(usize, 4), @typeInfo(CloseState).@"enum".field_names.len);
}

test "zix http3 quic: close state, open is the first state" {
    try std.testing.expectEqual(@as(u2, 0), @backingInt(CloseState.open));
}

