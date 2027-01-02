//! ZIX Webrtc table
//!
//! ### file: src/zix/udp/webrtc/table.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! WebRTC peer table: which address belongs to which connection.
//!
//! ### note:
//!
//! - Lookup is a walk. The ceiling is `max_peers`, which is tens rather than thousands, and this
//!   is the portable correctness path rather than the throughput one. A table keyed by hash is
//!   worth having when the per-core models arrive and the peer counts with them.
//! - A table with no free slot answers null rather than evicting. Dropping a live session to
//!   make room for an unauthenticated stranger is how one stranger ends everyone else's call.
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

/// One slot, either holding a peer or free.
pub const Slot = @import("table/Slot.zig");

/// The peers one worker holds.
pub const Table = @import("table/Table.zig");

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc: table, a new table holds nobody" {
    var peers = try Table.init(std.testing.allocator, 4);
    defer peers.deinit();

    try std.testing.expectEqual(@as(usize, 0), peers.live);
    try std.testing.expect(peers.earliestDeadline() == null);
}

test "zix webrtc: table, a table of 0 slots finds nobody" {
    var peers = try Table.init(std.testing.allocator, 0);
    defer peers.deinit();

    try std.testing.expect(peers.find(try std.Io.net.IpAddress.parse("127.0.0.1", 1)) == null);
}

