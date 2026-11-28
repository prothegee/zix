//! ZIX Http3 quic recv event
//!
//! ### file: src/zix/udp/http3/quic/recv_event.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The events that drive the receiving part of a stream (RFC 9000 3.2).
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

/// One receiving part event.
pub const RecvEvent = enum {
    recv_stream,
    recv_fin,
    recv_all_data,
    app_read_all,
    recv_reset,
    app_read_reset,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: recv event, has the six events" {
    try std.testing.expectEqual(@as(usize, 6), @typeInfo(RecvEvent).@"enum".field_names.len);
}

test "zix http3 quic: recv event, recv_stream is the first event" {
    try std.testing.expectEqual(@as(u3, 0), @backingInt(RecvEvent.recv_stream));
}

