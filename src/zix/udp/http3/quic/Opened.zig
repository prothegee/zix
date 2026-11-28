//! ZIX Http3 quic Opened
//!
//! ### file: src/zix/udp/http3/quic/Opened.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A decrypted QUIC packet: the recovered packet number and the plaintext frame
//! payload.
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

/// The full packet number, recovered from its truncated wire value.
packet_number: u64,
/// The plaintext frames, a view into the caller's output buffer.
payload: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: Opened, keeps the number and the payload" {
    const opened: Self = .{
        .packet_number = 300,
        .payload = "frames",
    };

    try std.testing.expectEqual(@as(u64, 300), opened.packet_number);
    try std.testing.expectEqualStrings("frames", opened.payload);
}

