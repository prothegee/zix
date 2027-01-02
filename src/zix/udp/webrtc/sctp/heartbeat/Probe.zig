//! ZIX Webrtc sctp heartbeat Probe
//!
//! ### file: src/zix/udp/webrtc/sctp/heartbeat/Probe.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What this endpoint puts in the blob it sends.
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
const heartbeat = @import("../heartbeat.zig");

// --------------------------------------------------------- //
// Fields:

/// Random per heartbeat, so an ack can be matched to the request that earned it.
nonce: u64,
/// When the heartbeat went out, on the caller's monotonic millisecond clock.
sent_ms: u64,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Round trip time, from this probe coming back.
///
/// Note:
/// - A clock that went backwards gives 0 rather than an enormous number.
///
/// Param:
/// now_ms - u64 (monotonic milliseconds, when the ack arrived)
///
/// Return:
/// - u64 milliseconds
pub fn roundTripMs(self: Self, now_ms: u64) u64 {
    return now_ms -| self.sent_ms;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: heartbeat probe, a probe round trips through a request and an ack" {
    const probe: Self = .{
        .nonce = 0x0123456789ABCDEF,
        .sent_ms = 4_000,
    };

    var request_buf: [heartbeat.PROBE_VALUE_LEN]u8 = undefined;
    const request = try heartbeat.writeProbe(&request_buf, probe);

    // The responder copies the blob back without looking inside it.
    var ack_buf: [heartbeat.PROBE_VALUE_LEN]u8 = undefined;
    const ack = try heartbeat.writeInfo(&ack_buf, try heartbeat.readInfo(request));

    try std.testing.expectEqualSlices(u8, request, ack);
    try std.testing.expectEqual(probe, heartbeat.readProbe(ack).?);
}

test "zix webrtc sctp: heartbeat probe, the round trip is measured off the ack" {
    const probe: Self = .{
        .nonce = 1,
        .sent_ms = 4_000,
    };

    try std.testing.expectEqual(@as(u64, 37), probe.roundTripMs(4_037));
}

test "zix webrtc sctp: heartbeat probe, a clock that went backwards gives no round trip" {
    const probe: Self = .{
        .nonce = 1,
        .sent_ms = 4_000,
    };

    try std.testing.expectEqual(@as(u64, 0), probe.roundTripMs(3_900));
}

