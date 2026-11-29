//! ZIX Http3 quic Maintenance
//!
//! ### file: src/zix/udp/http3/quic/Maintenance.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What the time-driven sweep found for one connection: whether to retransmit
//! and whether to free its slot.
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
// Fields:

/// A Probe Timeout fired and streams were rewound: pump the connection.
resend: bool = false,
/// The peer closed or fell silent past the idle limit: remove the connection.
/// Loss never sets it.
idle: bool = false,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: Maintenance, defaults to nothing to do" {
    const outcome: Self = .{};

    try std.testing.expect(!outcome.resend);
    try std.testing.expect(!outcome.idle);
}

