//! ZIX Http3 quic HandshakeFlight
//!
//! ### file: src/zix/udp/http3/quic/HandshakeFlight.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The ServerHello and the Handshake flight of one connection, kept until the
//! client has them, so a lost packet can go out again (RFC 9002 6).
//!
//! ### note:
//!
//! The payloads live in the worker ReplyPool. A packet sent again takes a new
//! packet number, the CRYPTO offset inside the payload stays the same.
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
const FlightPacket = @import("FlightPacket.zig");
const ReplyPool = @import("ReplyPool.zig");
const Space = @import("space.zig").Space;
const flow = @import("flow.zig");
const recovery = @import("recovery.zig");

// --------------------------------------------------------- //
// Fields:

/// The packets not acknowledged yet, the first `len` are valid.
packets: [MAX_PACKETS]FlightPacket = undefined,
/// How many of `packets` are in use.
len: usize = 0,
/// The next packet number, Initial then Handshake.
next_pn: [2]u32 = @splat(0),
/// The largest packet number acknowledged, Initial then Handshake.
largest_acked: [2]?u32 = @splat(null),
/// Consecutive Probe Timeouts without an ACK (RFC 9002 6.2.1).
pto_backoff: u6 = 0,

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// Cap on the backoff shift, 64x the base timeout.
const MAX_BACKOFF: u6 = 6;

/// A repeated ClientHello may span several datagrams, so packets this fresh are
/// not sent again for it.
const REPEAT_GAP_US: u64 = 25_000;

fn spaceIndex(space: Space) usize {
    return if (space == .initial) 0 else 1;
}

/// Give the slot of packet `index` back and close the gap, order kept.
fn drop(self: *Self, pool: *ReplyPool, index: usize) void {
    pool.release(self.packets[index].slot);

    const tail = self.packets[index + 1 .. self.len];
    std.mem.copyForwards(FlightPacket, self.packets[index..][0..tail.len], tail);
    self.len -= 1;
}

fn isAcked(ack: flow.Ack, packet_number: u32) bool {
    for (ack.ranges[0..ack.range_len]) |range| {
        if (packet_number >= range.smallest and packet_number <= range.largest) return true;
    }

    return false;
}

/// Mark packets lost that were sent before an acknowledged one (RFC 9002 6.1).
fn markOvertaken(self: *Self, now_us: u64, smoothed_us: u64) bool {
    var any = false;
    for (self.pending()) |*packet| {
        if (packet.waiting) continue;

        const largest = self.largest_acked[spaceIndex(packet.space)] orelse continue;
        packet.waiting = recovery.packetLost(
            packet.packet_number,
            largest,
            now_us -| packet.send_time_us,
            smoothed_us,
            smoothed_us,
        );
        any = any or packet.waiting;
    }

    return any;
}

// --------------------------------------------------------- //
// Public:

/// The most packets tracked: the ServerHello and the longest Handshake flight.
pub const MAX_PACKETS: usize = 13;

/// The packets not acknowledged yet, in send order.
///
/// Return:
/// - []FlightPacket
pub fn pending(self: *Self) []FlightPacket {
    return self.packets[0..self.len];
}

/// Track a held payload. It waits until markSent.
///
/// Param:
/// slot - u16 (the ReplyPool slot, owned by the flight from here on)
/// space - Space (initial or handshake)
///
/// Return:
/// - bool (false when the flight is full, the slot stays with the caller)
pub fn push(self: *Self, slot: u16, space: Space) bool {
    if (self.len == MAX_PACKETS) return false;

    self.packets[self.len] = .{
        .slot = slot,
        .space = space,
    };
    self.len += 1;

    return true;
}

/// The next packet number of a space. Each number is handed out once.
///
/// Param:
/// space - Space (initial or handshake)
///
/// Return:
/// - u32
pub fn takePacketNumber(self: *Self, space: Space) u32 {
    const next = &self.next_pn[spaceIndex(space)];
    defer next.* += 1;

    return next.*;
}

/// Apply an ACK frame: drop what arrived.
///
/// Note:
/// - An ACK of a number never sent is ignored.
///
/// Param:
/// pool - *ReplyPool (holds the payloads)
/// space - Space (the space the ACK arrived in)
/// ack - flow.Ack (the parsed frame)
/// now_us - u64 (monotonic time)
///
/// Return:
/// - ?u64 (an RTT sample in microseconds, null when the largest is not new)
pub fn onAck(self: *Self, pool: *ReplyPool, space: Space, ack: flow.Ack, now_us: u64) ?u64 {
    const slot = spaceIndex(space);
    if (ack.largest >= self.next_pn[slot]) return null;

    const largest: u32 = @intCast(ack.largest);
    self.largest_acked[slot] = @max(self.largest_acked[slot] orelse 0, largest);

    var sample: ?u64 = null;
    var index: usize = 0;
    while (index < self.len) {
        const packet = self.packets[index];
        const arrived =
            packet.space == space and
            packet.send_time_us != 0 and
            isAcked(ack, packet.packet_number);
        if (!arrived) {
            index += 1;
            continue;
        }

        if (packet.packet_number == largest) sample = now_us -| packet.send_time_us;
        self.pto_backoff = 0;
        self.drop(pool, index);
    }

    return sample;
}

/// Mark packets to send again: overtaken by an ACK, or every one after a Probe
/// Timeout (RFC 9002 6.2).
///
/// Param:
/// now_us - u64 (monotonic time)
/// smoothed_us - u64 (the smoothed RTT)
/// pto_us - u64 (the base Probe Timeout)
///
/// Return:
/// - bool (true when a packet became due)
pub fn onTimer(self: *Self, now_us: u64, smoothed_us: u64, pto_us: u64) bool {
    if (self.markOvertaken(now_us, smoothed_us)) return true;

    var oldest: ?u64 = null;
    for (self.pending()) |*packet| {
        if (packet.waiting) continue;

        oldest = @min(oldest orelse packet.send_time_us, packet.send_time_us);
    }
    const sent_us = oldest orelse return false;
    if (now_us -| sent_us < recovery.ptoWithBackoff(pto_us, self.pto_backoff)) return false;

    for (self.pending()) |*packet| packet.waiting = true;
    if (self.pto_backoff < MAX_BACKOFF) self.pto_backoff += 1;

    return true;
}

/// Mark every packet to send again, because the client repeated its ClientHello
/// (RFC 9002 6.2.3).
///
/// Param:
/// now_us - u64 (monotonic time)
///
/// Return:
/// - void
pub fn onRepeatedHello(self: *Self, now_us: u64) void {
    for (self.pending()) |*packet| {
        if (now_us -| packet.send_time_us >= REPEAT_GAP_US) packet.waiting = true;
    }
}

/// Drop every packet of a space, once the client proved it has them.
///
/// Param:
/// pool - *ReplyPool (holds the payloads)
/// space - Space (initial or handshake)
///
/// Return:
/// - void
pub fn releaseSpace(self: *Self, pool: *ReplyPool, space: Space) void {
    var index: usize = 0;
    while (index < self.len) {
        if (self.packets[index].space == space) self.drop(pool, index) else index += 1;
    }
}

/// Drop every packet.
///
/// Param:
/// pool - *ReplyPool (holds the payloads)
///
/// Return:
/// - void
pub fn releaseAll(self: *Self, pool: *ReplyPool) void {
    for (self.pending()) |packet| pool.release(packet.slot);
    self.len = 0;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const TEST_RTT_US: u64 = 10_000;
const TEST_PTO_US: u64 = 50_000;

fn testPool() !ReplyPool {
    return ReplyPool.init(std.testing.allocator, 16, 8);
}

/// A flight of one Initial and `handshakes` Handshake packets, all sent at `now_us`.
fn testFlight(pool: *ReplyPool, handshakes: usize, now_us: u64) !Self {
    var flight: Self = .{};
    for (0..handshakes + 1) |index| {
        const space: Space = if (index == 0) .initial else .handshake;
        try std.testing.expect(flight.push(pool.hold("data").?, space));
        flight.packets[index].markSent(flight.takePacketNumber(space), now_us);
    }

    return flight;
}

fn testAck(smallest: u64, largest: u64) flow.Ack {
    var ack: flow.Ack = .{
        .largest = largest,
        .delay_us = 0,
        .ranges = undefined,
        .range_len = 1,
        .ecn = null,
        .consumed = 0,
    };
    ack.ranges[0] = .{
        .smallest = smallest,
        .largest = largest,
    };

    return ack;
}

fn testWaiting(flight: *Self) usize {
    var count: usize = 0;
    for (flight.pending()) |packet| count += @intFromBool(packet.waiting);

    return count;
}

test "zix http3 quic: HandshakeFlight, an ACK drops only its own space" {
    var pool = try testPool();
    defer pool.deinit(std.testing.allocator);
    var flight = try testFlight(&pool, 2, 1_000);

    const sample = flight.onAck(&pool, .handshake, testAck(0, 0), 5_000);

    try std.testing.expectEqual(@as(?u64, 4_000), sample);
    try std.testing.expectEqual(@as(usize, 2), flight.len);
    try std.testing.expectEqual(Space.initial, flight.packets[0].space);
    try std.testing.expectEqual(@as(u32, 1), flight.packets[1].packet_number);
    try std.testing.expectEqual(@as(usize, 14), pool.free_count);
}

test "zix http3 quic: HandshakeFlight, an ACK past the last sent number is ignored" {
    var pool = try testPool();
    defer pool.deinit(std.testing.allocator);
    var flight = try testFlight(&pool, 2, 1_000);

    try std.testing.expect(flight.onAck(&pool, .handshake, testAck(0, 2), 5_000) == null);
    try std.testing.expectEqual(@as(usize, 3), flight.len);
}

test "zix http3 quic: HandshakeFlight, a packet never sent is not acknowledged" {
    var pool = try testPool();
    defer pool.deinit(std.testing.allocator);
    var flight = try testFlight(&pool, 1, 1_000);
    try std.testing.expect(flight.push(pool.hold("late").?, .handshake));

    _ = flight.onAck(&pool, .handshake, testAck(0, 0), 5_000);

    try std.testing.expectEqual(@as(usize, 2), flight.len);
    try std.testing.expect(flight.packets[1].waiting);
}

test "zix http3 quic: HandshakeFlight, a packet overtaken by an ACK is due" {
    var pool = try testPool();
    defer pool.deinit(std.testing.allocator);
    var flight = try testFlight(&pool, 2, 1_000);
    _ = flight.onAck(&pool, .handshake, testAck(1, 1), 11_000);

    try std.testing.expect(!flight.onTimer(11_000, TEST_RTT_US, TEST_PTO_US));
    try std.testing.expect(flight.onTimer(13_000, TEST_RTT_US, TEST_PTO_US));
    try std.testing.expectEqual(@as(usize, 1), testWaiting(&flight));
}

test "zix http3 quic: HandshakeFlight, a Probe Timeout makes every packet due" {
    var pool = try testPool();
    defer pool.deinit(std.testing.allocator);
    var flight = try testFlight(&pool, 2, 1_000);

    try std.testing.expect(!flight.onTimer(50_999, TEST_RTT_US, TEST_PTO_US));
    try std.testing.expect(flight.onTimer(51_000, TEST_RTT_US, TEST_PTO_US));
    try std.testing.expectEqual(@as(usize, 3), testWaiting(&flight));
}

test "zix http3 quic: HandshakeFlight, a second Probe Timeout waits twice as long" {
    var pool = try testPool();
    defer pool.deinit(std.testing.allocator);
    var flight = try testFlight(&pool, 0, 1_000);
    try std.testing.expect(flight.onTimer(51_000, TEST_RTT_US, TEST_PTO_US));
    flight.packets[0].markSent(flight.takePacketNumber(.initial), 51_000);

    try std.testing.expectEqual(@as(u32, 1), flight.packets[0].packet_number);
    try std.testing.expect(!flight.onTimer(150_999, TEST_RTT_US, TEST_PTO_US));
    try std.testing.expect(flight.onTimer(151_000, TEST_RTT_US, TEST_PTO_US));
}

test "zix http3 quic: HandshakeFlight, an empty flight has no timer" {
    var flight: Self = .{};

    try std.testing.expect(!flight.onTimer(std.math.maxInt(u64), TEST_RTT_US, TEST_PTO_US));
}

test "zix http3 quic: HandshakeFlight, a repeated ClientHello skips fresh packets" {
    var pool = try testPool();
    defer pool.deinit(std.testing.allocator);
    var flight = try testFlight(&pool, 1, 1_000);

    flight.onRepeatedHello(25_999);
    try std.testing.expectEqual(@as(usize, 0), testWaiting(&flight));

    flight.onRepeatedHello(26_000);
    try std.testing.expectEqual(@as(usize, 2), testWaiting(&flight));
}

test "zix http3 quic: HandshakeFlight, a full flight refuses one more" {
    var pool = try testPool();
    defer pool.deinit(std.testing.allocator);
    var flight = try testFlight(&pool, MAX_PACKETS - 1, 1_000);

    try std.testing.expect(!flight.push(0, .handshake));
}

test "zix http3 quic: HandshakeFlight, releases give every slot back" {
    var pool = try testPool();
    defer pool.deinit(std.testing.allocator);
    var flight = try testFlight(&pool, 3, 1_000);

    flight.releaseSpace(&pool, .initial);
    try std.testing.expectEqual(@as(usize, 3), flight.len);

    flight.releaseAll(&pool);
    try std.testing.expectEqual(@as(usize, 0), flight.len);
    try std.testing.expectEqual(@as(usize, 16), pool.free_count);
}

