//! ZIX Http2 Grpc ConnEntry
//!
//! ### file: src/zix/tcp/http2/grpc/ConnEntry.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One live gRPC .ASYNC connection: its socket and its mux state, tracked by the
//! ConnRegistry so the server stop can reach it.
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
const MuxConn = @import("mux/MuxConn.zig");

// --------------------------------------------------------- //
// Fields:

fd: std.posix.fd_t,
/// The connection state served on fd.
conn: *MuxConn,
/// Set while the entry is in a ConnRegistry, which owns prev and next.
linked: bool = false,
prev: ?*Self = null,
next: ?*Self = null,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http2 grpc: ConnEntry, starts outside a registry" {
    const entry: Self = .{
        .fd = 5,
        .conn = undefined,
    };

    try std.testing.expect(!entry.linked);
    try std.testing.expectEqual(@as(?*Self, null), entry.prev);
    try std.testing.expectEqual(@as(?*Self, null), entry.next);
}

test "zix http2 grpc: ConnEntry, keeps its socket" {
    const entry: Self = .{
        .fd = 7,
        .conn = undefined,
    };

    try std.testing.expectEqual(@as(std.posix.fd_t, 7), entry.fd);
}

