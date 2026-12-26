//! ZIX Http1 ConnEntry
//!
//! ### file: src/zix/tcp/http1/ConnEntry.zig
//! 
//! ### author: Prana Ron
//! 
//! ---------------------------------------------------------
//! 
//! ### brief:
//! 
//! One live connection tracked by the timeout registry.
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
const TlsConn = @import("tls_mux/TlsConn.zig");

// --------------------------------------------------------- //
// Fields:

fd: std.posix.fd_t,
done: std.atomic.Value(bool) = .init(false),
/// When ConnRegistry.evict shuts the connection down. The default never comes.
deadline: std.Io.Clock.Timestamp = .{
    .raw = .{ .nanoseconds = std.math.maxInt(i96) },
    .clock = .real,
},
/// No request was read from the connection yet.
fresh: bool = true,
/// The TLS state of the connection, null for cleartext.
tls: ?*TlsConn = null,
/// Set while the entry is in a ConnRegistry, which owns prev and next.
linked: bool = false,
prev: ?*Self = null,
next: ?*Self = null,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http1: ConnEntry, starts not done" {
    const entry: @This() = .{
        .fd = 3,
        .deadline = std.Io.Clock.Timestamp.now(std.testing.io, .real),
    };

    try std.testing.expect(!entry.done.load(.acquire));
}

test "zix http1: ConnEntry, done is one way" {
    var entry: @This() = .{
        .fd = 4,
        .deadline = std.Io.Clock.Timestamp.now(std.testing.io, .real),
    };

    entry.done.store(true, .release);

    try std.testing.expect(entry.done.load(.acquire));
}

test "zix http1: ConnEntry, starts fresh and outside a registry" {
    const entry: @This() = .{
        .fd = 5,
    };

    try std.testing.expect(entry.fresh);
    try std.testing.expect(!entry.linked);
    try std.testing.expectEqual(@as(?*Self, null), entry.prev);
    try std.testing.expectEqual(@as(?*Self, null), entry.next);
}

test "zix http1: ConnEntry, the default deadline is past now" {
    const entry: @This() = .{
        .fd = 6,
    };
    const now = std.Io.Clock.Timestamp.now(std.testing.io, .real);

    try std.testing.expect(!now.compare(.gte, entry.deadline));
}

test "zix http1: ConnEntry, starts as cleartext" {
    const entry: @This() = .{
        .fd = 5,
    };

    try std.testing.expect(entry.tls == null);
}

