//! ZIX Webrtc dtls session state
//!
//! ### file: src/zix/udp/webrtc/dtls_session/state.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Where the handshake has reached.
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

/// Where the handshake has reached.
pub const State = enum {
    /// Waiting for a ClientHello. Also where a session sits after answering one with a cookie,
    /// because that answer left nothing behind.
    AWAITING_HELLO,
    /// The server flight is out, waiting on ClientKeyExchange and the client Finished.
    AWAITING_FINISH,
    /// Keys are agreed and application data flows.
    ESTABLISHED,
    /// The handshake is over and did not succeed. The session is dead.
    FAILED,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc: dtls State, members keep their order" {
    try std.testing.expect(@backingInt(State.AWAITING_HELLO) < @backingInt(State.FAILED));
}

test "zix webrtc: dtls State, an unknown name has no member" {
    try std.testing.expect(std.meta.stringToEnum(State, "AWAITING_HELLO") == .AWAITING_HELLO);
    try std.testing.expect(std.meta.stringToEnum(State, "awaiting_hello") == null);
}

