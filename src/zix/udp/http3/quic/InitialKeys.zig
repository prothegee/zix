//! ZIX Http3 quic InitialKeys
//!
//! ### file: src/zix/udp/http3/quic/InitialKeys.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Whether an endpoint still holds its Initial keys (RFC 9001 4.9.1). They go early
//! because Initial packets are not authenticated.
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
const Endpoint = @import("endpoint.zig").Endpoint;

// --------------------------------------------------------- //
// Fields:

/// The endpoint role, it picks the discard trigger.
role: Endpoint,
/// True until the keys are discarded.
present: bool = true,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// A server discards Initial keys when it first processes a Handshake packet.
///
/// Return:
/// - void
pub fn onHandshakeProcessed(self: *Self) void {
    if (self.role == .server) self.present = false;
}

/// A client discards Initial keys when it first sends a Handshake packet.
///
/// Return:
/// - void
pub fn onHandshakeSent(self: *Self) void {
    if (self.role == .client) self.present = false;
}

/// Whether the endpoint may still send Initial packets.
///
/// Return:
/// - bool (false after the discard)
pub fn maySendInitial(self: Self) bool {
    return self.present;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: InitialKeys, a server discards on a processed Handshake packet" {
    var keys: Self = .{
        .role = .server,
    };
    keys.onHandshakeSent();
    try std.testing.expect(keys.maySendInitial());

    keys.onHandshakeProcessed();
    try std.testing.expect(!keys.maySendInitial());
}

test "zix http3 quic: InitialKeys, a client discards on a sent Handshake packet" {
    var keys: Self = .{
        .role = .client,
    };
    keys.onHandshakeProcessed();
    try std.testing.expect(keys.maySendInitial());

    keys.onHandshakeSent();
    try std.testing.expect(!keys.maySendInitial());
}

