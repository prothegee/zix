//! ZIX tls session track
//!
//! ### file: src/zix/tls/tls_session/track.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The TLS version a session runs, with the state that version keeps.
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
const tlz = @import("tlz");

// --------------------------------------------------------- //
// Public:

/// The largest TLS 1.2 ClientKeyExchange message a session keeps.
pub const KEY_EXCHANGE_SIZE: usize = 256;

/// What the handshake settled on so far.
pub const Track = union(enum) {
    /// No version picked yet
    NONE,
    /// HelloRetryRequest sent, the second ClientHello continues from here
    RETRY: struct {
        transcript: @FieldType(tlz.RetryState, "transcript"),
        group: @FieldType(tlz.RetryState, "group"),
    },
    /// TLS 1.2 first flight sent, the client Finished is still to come
    TLS12_WAIT: struct {
        state: tlz.Server12.State,
        key_exchange: [KEY_EXCHANGE_SIZE]u8 = undefined,
        key_exchange_len: usize = 0,
    },
    TLS13: tlz.Connection,
    TLS12: tlz.Server12.Connection,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix tls: track, a fresh track has no version" {
    const track: Track = .NONE;

    try std.testing.expect(track != .TLS13);
    try std.testing.expect(track != .TLS12);
}

test "zix tls: track, stays under one KiB" {
    try std.testing.expect(@sizeOf(Track) < 1024);
}

