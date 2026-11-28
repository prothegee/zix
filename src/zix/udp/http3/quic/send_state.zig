//! ZIX Http3 quic send state
//!
//! ### file: src/zix/udp/http3/quic/send_state.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The states of the sending part of a stream (RFC 9000 3.1, Figure 2).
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

/// One sending part state.
pub const SendState = enum {
    ready,
    send,
    data_sent,
    data_recvd,
    reset_sent,
    reset_recvd,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: send state, has the six RFC 9000 3.1 states" {
    try std.testing.expectEqual(@as(usize, 6), @typeInfo(SendState).@"enum".field_names.len);
}

test "zix http3 quic: send state, ready is the first state" {
    try std.testing.expectEqual(@as(u3, 0), @backingInt(SendState.ready));
}

