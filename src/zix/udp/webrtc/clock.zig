//! ZIX Webrtc clock
//!
//! ### file: src/zix/udp/webrtc/clock.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The clock every WebRTC deadline is counted on: monotonic milliseconds.
//!
//! ### note:
//!
//! Only the dispatch loops read it. Everything below them takes the time as a parameter.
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

/// Monotonic milliseconds from an unspecified start.
///
/// Note:
/// - Only the difference between two readings means anything.
///
/// Param:
/// io - std.Io (the io the server runs on)
///
/// Return:
/// - u64 (0 when the clock reads below its own start)
pub fn nowMs(io: std.Io) u64 {
    const reading = std.Io.Clock.Timestamp.now(io, .awake).raw.toMilliseconds();

    return if (reading > 0) @intCast(reading) else 0;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc: clock, nowMs never goes back" {
    const first = nowMs(std.testing.io);
    const second = nowMs(std.testing.io);

    try std.testing.expect(second >= first);
}

test "zix webrtc: clock, nowMs moves with a sleep" {
    const before = nowMs(std.testing.io);
    try std.testing.io.sleep(.fromMilliseconds(5), .awake);

    try std.testing.expect(nowMs(std.testing.io) >= before + 4);
}

