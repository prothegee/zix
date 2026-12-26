//! ZIX Http3 quic SentRange
//!
//! ### file: src/zix/udp/http3/quic/SentRange.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One entry of the per-connection sent-packet log: a sent range with its
//! packet number, send time, and whether it awaits an ACK.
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

/// The 1-RTT packet number it went out on.
packet_number: u64 = 0,
/// Monotonic send time in microseconds.
send_time_us: u64 = 0,
/// The stream the range belongs to.
stream_id: u64 = 0,
/// Where the range starts in the stream.
offset: usize = 0,
/// Range length in bytes.
length: u32 = 0,
/// True while sent and not yet acknowledged or declared lost.
in_flight: bool = false,
/// The held copy of a coalesced packet, null for a stream range.
reply_slot: ?u16 = null,
/// True for a coalesced packet declared lost and not sent again yet.
lost: bool = false,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Whether the entry still tracks something, so it must not be overwritten.
///
/// Return:
/// - bool
pub fn busy(self: *const Self) bool {
    return self.in_flight or self.lost;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: SentRange, defaults to an empty entry" {
    const entry: Self = .{};

    try std.testing.expect(!entry.in_flight);
    try std.testing.expectEqual(@as(u32, 0), entry.length);
    try std.testing.expect(!entry.busy());
}

test "zix http3 quic: SentRange, a lost entry stays busy" {
    const entry: Self = .{
        .lost = true,
    };

    try std.testing.expect(entry.busy());
}

