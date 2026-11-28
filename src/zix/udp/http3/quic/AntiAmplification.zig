//! ZIX Http3 quic AntiAmplification
//!
//! ### file: src/zix/udp/http3/quic/AntiAmplification.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The server anti-amplification budget before the client address is validated (RFC
//! 9000 8.1): at most three times the bytes received.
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

/// Bytes received on the connection.
received: u64 = 0,
/// Bytes sent on the connection.
sent: u64 = 0,
/// True once the address is validated, which lifts the cap.
validated: bool = false,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Count bytes received (RFC 9000 8.1).
///
/// Param:
/// bytes - u64 (the received datagram size)
///
/// Return:
/// - void
pub fn onReceive(self: *Self, bytes: u64) void {
    self.received += bytes;
}

/// Count bytes sent (RFC 9000 8.1).
///
/// Param:
/// bytes - u64 (the sent datagram size)
///
/// Return:
/// - void
pub fn onSend(self: *Self, bytes: u64) void {
    self.sent += bytes;
}

/// Whether sending `bytes` more stays within the 3x cap, or the cap is lifted.
///
/// Param:
/// bytes - u64 (the size about to be sent)
///
/// Return:
/// - bool (true when allowed)
pub fn maySend(self: Self, bytes: u64) bool {
    return self.validated or self.sent + bytes <= 3 * self.received;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: AntiAmplification, allows exactly three times the received bytes" {
    var anti: Self = .{};
    anti.onReceive(1200);

    try std.testing.expect(anti.maySend(3600));
    try std.testing.expect(!anti.maySend(3601));
}

test "zix http3 quic: AntiAmplification, sent bytes use up the budget" {
    var anti: Self = .{};
    anti.onReceive(1200);
    anti.onSend(3000);

    try std.testing.expect(anti.maySend(600));
    try std.testing.expect(!anti.maySend(601));
}

test "zix http3 quic: AntiAmplification, a validated address lifts the cap" {
    var anti: Self = .{
        .validated = true,
    };
    anti.onReceive(100);

    try std.testing.expect(anti.maySend(1_000_000));
}

test "zix http3 quic: AntiAmplification, nothing received allows nothing" {
    const anti: Self = .{};

    try std.testing.expect(anti.maySend(0));
    try std.testing.expect(!anti.maySend(1));
}

