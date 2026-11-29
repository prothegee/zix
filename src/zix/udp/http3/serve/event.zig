//! ZIX Http3 serve event
//!
//! ### file: src/zix/udp/http3/serve/event.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What processing one datagram produced, for the serve step to act on and log.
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

/// The outcome of serve.processDatagram.
pub const Event = union(enum) {
    /// Not a parseable QUIC packet, or the table was full.
    ignored,
    /// Demuxed to a connection with nothing further to do.
    demuxed,
    /// A long-header Initial that failed to decrypt under the Initial keys.
    decrypt_failed,
    /// An Initial decrypted, no complete ClientHello yet: its packet number.
    initial_opened: u64,
    /// A complete ClientHello: its byte length.
    client_hello: usize,
    /// An Initial decrypted but the ClientHello failed to parse.
    parse_alert,
    /// A client Handshake packet decrypted with the Handshake keys.
    handshake_opened,
    /// A client 1-RTT packet decrypted: the request is readable.
    request_opened,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 serve: event, has the eight outcomes" {
    try std.testing.expectEqual(@as(usize, 8), @typeInfo(Event).@"union".field_names.len);
}

test "zix http3 serve: event, carries the ClientHello length" {
    const event: Event = .{
        .client_hello = 512,
    };

    try std.testing.expectEqual(@as(usize, 512), event.client_hello);
}

