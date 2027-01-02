//! ZIX Webrtc media report NtpTimestamp
//!
//! ### file: src/zix/udp/webrtc/media/report/NtpTimestamp.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A 64-bit NTP timestamp, split the way RFC 3550 6.4.1 writes it.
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

seconds: u32,
fraction: u32,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// The middle 32 bits, which is the form a report block echoes back (RFC 3550 6.4.1).
///
/// Note:
/// - The low 16 bits of the seconds and the high 16 bits of the fraction. Round-trip time is
///   measured from this, so taking the wrong half makes every measurement nonsense.
///
/// Return:
/// - u32
pub fn middle32(self: Self) u32 {
    return (self.seconds << 16) | (self.fraction >> 16);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc media: report middle32, it takes the low seconds and the high fraction" {
    const stamp = Self{
        .seconds = 0x83AA7E80,
        .fraction = 0x12345678,
    };

    try std.testing.expectEqual(@as(u32, 0x7E801234), stamp.middle32());
}

