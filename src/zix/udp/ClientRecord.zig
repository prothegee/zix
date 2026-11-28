//! ZIX Udp ClientRecord
//!
//! ### file: src/zix/udp/ClientRecord.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One peer the typed UDP server has heard from: its address, when it last
//! sent, and the index the server gave it.
//!
//! ### note:
//!
//! index is a counter for log lines, not a stable identity. A peer that goes
//! quiet and comes back gets a new index. Identity is the application's job.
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

/// Peer address the datagrams came from.
from: std.Io.net.IpAddress,
/// When the peer last sent an accepted packet.
last_seen: std.Io.Clock.Timestamp,
/// 1-based connection counter, for log lines.
index: usize,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testRecord(port: u16, index: usize) !Self {
    return .{
        .from = try std.Io.net.IpAddress.parse("127.0.0.1", port),
        .last_seen = std.Io.Clock.Timestamp.now(std.testing.io, .awake),
        .index = index,
    };
}

test "zix udp: ClientRecord, keeps the peer address" {
    const record = try testRecord(9101, 1);
    const expected = try std.Io.net.IpAddress.parse("127.0.0.1", 9101);

    try std.testing.expect(record.from.eql(&expected));
}

test "zix udp: ClientRecord, keeps the index" {
    const record = try testRecord(9101, 7);

    try std.testing.expectEqual(@as(usize, 7), record.index);
}

test "zix udp: ClientRecord, a different port is a different peer" {
    const first = try testRecord(9101, 1);
    const second = try testRecord(9102, 2);

    try std.testing.expect(!first.from.eql(&second.from));
}

test "zix udp: ClientRecord, last_seen does not run ahead of now" {
    const record = try testRecord(9101, 1);
    const now = std.Io.Clock.Timestamp.now(std.testing.io, .awake);
    const elapsed = std.Io.Clock.Timestamp.durationTo(record.last_seen, now);

    try std.testing.expect(elapsed.raw.toMilliseconds() >= 0);
}

test "zix udp: ClientRecord, keeps an IPv6 peer" {
    const record: Self = .{
        .from = try std.Io.net.IpAddress.parse("::1", 9101),
        .last_seen = std.Io.Clock.Timestamp.now(std.testing.io, .awake),
        .index = 1,
    };

    try std.testing.expect(record.from == .ip6);
}

