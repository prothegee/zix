//! ZIX Webrtc sctp association Outcome
//!
//! ### file: src/zix/udp/webrtc/sctp/association/Outcome.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What handling one packet did.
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

/// A packet to send back, borrowing the caller's output buffer.
reply: ?[]const u8 = null,
/// The handshake completed on this packet.
established: bool = false,
/// The peer aborted, or this endpoint did. The association is dead either way.
aborted: bool = false,
/// The graceful close finished.
closed: bool = false,
/// Messages may be waiting, see `nextMessage`.
delivered: bool = false,
/// A RE-CONFIG chunk arrived, and this is its value, borrowed from the datagram handed in.
/// Stream reset is driven by the layer that owns the channels, so it is passed up untouched.
reconfig: ?[]const u8 = null,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: association Outcome, the default reports nothing" {
    const outcome: Self = .{};

    try std.testing.expect(outcome.reply == null);
    try std.testing.expect(outcome.reconfig == null);
    try std.testing.expect(!outcome.established);
    try std.testing.expect(!outcome.aborted);
    try std.testing.expect(!outcome.closed);
    try std.testing.expect(!outcome.delivered);
}

test "zix webrtc sctp: association Outcome, an empty RE-CONFIG value is not the same as none" {
    const outcome: Self = .{ .reconfig = "" };

    try std.testing.expect(outcome.reconfig != null);
}

