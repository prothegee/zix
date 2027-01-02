//! ZIX Webrtc datachannel channel state
//!
//! ### file: src/zix/udp/webrtc/datachannel/channel/state.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Where a channel is in its life.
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

/// Where a channel is in its life.
pub const State = enum {
    /// A DATA_CHANNEL_OPEN went out and nothing has come back yet. Messages may already be sent.
    CONNECTING,
    OPEN,
    /// A stream reset is under way, in one direction or both.
    CLOSING,
    /// Both streams have been reset, so the identifier can be used again.
    CLOSED,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc datachannel: State, members keep their order" {
    try std.testing.expect(@backingInt(State.CONNECTING) < @backingInt(State.CLOSED));
}

test "zix webrtc datachannel: State, an unknown name has no member" {
    try std.testing.expect(std.meta.stringToEnum(State, "CONNECTING") == .CONNECTING);
    try std.testing.expect(std.meta.stringToEnum(State, "connecting") == null);
}

