//! ZIX Http3 quic close event
//!
//! ### file: src/zix/udp/http3/quic/close_event.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The events that drive connection termination (RFC 9000 10.2).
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

/// One termination event.
pub const CloseEvent = enum {
    send_close,
    recv_close,
    timeout,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: close event, has the three events" {
    try std.testing.expectEqual(@as(usize, 3), @typeInfo(CloseEvent).@"enum".field_names.len);
}

test "zix http3 quic: close event, timeout is the last event" {
    try std.testing.expectEqual(@as(u2, 2), @backingInt(CloseEvent.timeout));
}

