//! ZIX Http3 h3 request state
//!
//! ### file: src/zix/udp/http3/h3/request_state.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The position in a request frame sequence (RFC 9114 4.1): HEADERS, optional DATA,
//! an optional trailing HEADERS, then nothing.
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

/// One request sequence position.
pub const RequestState = enum {
    initial,
    header_seen,
    trailer_seen,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 h3: request state, has the three positions" {
    try std.testing.expectEqual(@as(usize, 3), @typeInfo(RequestState).@"enum".field_names.len);
}

test "zix http3 h3: request state, initial is the first position" {
    try std.testing.expectEqual(@as(u2, 0), @backingInt(RequestState.initial));
}

