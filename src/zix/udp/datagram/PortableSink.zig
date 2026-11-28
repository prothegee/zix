//! ZIX Udp datagram PortableSink
//!
//! ### file: src/zix/udp/datagram/PortableSink.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The std.Io socket a send batch flushes through where there is no raw
//! descriptor (every target but Linux).
//!
//! ### note:
//!
//! A reply queued into a full batch flushes mid-handler with whatever
//! descriptor the caller holds. Off Linux that descriptor was never opened, so
//! the batch sends through this socket instead, or the replies would be
//! dropped without a report.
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

/// Bound datagram socket the replies leave through.
socket: std.Io.net.Socket,
/// Io the socket belongs to.
io: std.Io,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix udp datagram: PortableSink, keeps the socket and io" {
    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    const socket = try address.bind(std.testing.io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
    defer socket.close(std.testing.io);

    const sink: Self = .{
        .socket = socket,
        .io = std.testing.io,
    };

    try std.testing.expectEqual(socket.handle, sink.socket.handle);
    try std.testing.expect(sink.socket.address.getPort() != 0);
}

