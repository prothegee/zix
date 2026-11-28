//! ZIX Http3 quic recv state
//!
//! ### file: src/zix/udp/http3/quic/recv_state.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The states of the receiving part of a stream (RFC 9000 3.2, Figure 3).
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

/// One receiving part state.
pub const RecvState = enum {
    recv,
    size_known,
    data_recvd,
    data_read,
    reset_recvd,
    reset_read,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: recv state, has the six RFC 9000 3.2 states" {
    try std.testing.expectEqual(@as(usize, 6), @typeInfo(RecvState).@"enum".field_names.len);
}

test "zix http3 quic: recv state, recv is the first state" {
    try std.testing.expectEqual(@as(u3, 0), @backingInt(RecvState.recv));
}

