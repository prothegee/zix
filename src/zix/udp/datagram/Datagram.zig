//! ZIX Udp datagram Datagram
//!
//! ### file: src/zix/udp/datagram/Datagram.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One received datagram: the payload bytes and the sender address the kernel
//! reported.
//!
//! ### note:
//!
//! data borrows the receive buffer. It is valid until that buffer is reused.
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

/// Payload bytes, a view into the receive buffer.
data: []const u8,
/// Sender address, dual-stack, port big-endian.
from: std.posix.sockaddr.in6,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix udp datagram: Datagram, keeps the payload view" {
    const buf = "ping";
    const datagram: Self = .{
        .data = buf,
        .from = std.mem.zeroes(std.posix.sockaddr.in6),
    };

    try std.testing.expectEqualStrings("ping", datagram.data);
    try std.testing.expect(datagram.data.ptr == buf.ptr);
}

test "zix udp datagram: Datagram, keeps the sender port" {
    var from = std.mem.zeroes(std.posix.sockaddr.in6);
    from.port = std.mem.nativeToBig(u16, 9100);

    const datagram: Self = .{
        .data = "",
        .from = from,
    };

    try std.testing.expectEqual(std.mem.nativeToBig(u16, 9100), datagram.from.port);
}

test "zix udp datagram: Datagram, accepts an empty payload" {
    const datagram: Self = .{
        .data = "",
        .from = std.mem.zeroes(std.posix.sockaddr.in6),
    };

    try std.testing.expectEqual(@as(usize, 0), datagram.data.len);
}

