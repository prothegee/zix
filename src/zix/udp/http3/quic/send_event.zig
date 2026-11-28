//! ZIX Http3 quic send event
//!
//! ### file: src/zix/udp/http3/quic/send_event.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The events that drive the sending part of a stream (RFC 9000 3.1).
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

/// One sending part event.
pub const SendEvent = enum {
    send_stream,
    send_fin,
    recv_all_acks,
    send_reset,
    recv_reset_ack,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: send event, has the five events" {
    try std.testing.expectEqual(@as(usize, 5), @typeInfo(SendEvent).@"enum".field_names.len);
}

test "zix http3 quic: send event, send_stream is the first event" {
    try std.testing.expectEqual(@as(u3, 0), @backingInt(SendEvent.send_stream));
}

