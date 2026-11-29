//! ZIX Http3 h3 reassembly PendingStream
//!
//! ### file: src/zix/udp/http3/h3/reassembly/PendingStream.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One request stream being assembled from its STREAM frames: bytes at their
//! offsets, the contiguous prefix, the final size, and the stream credit.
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
const ConnId = @import("../../quic/ConnId.zig");

// --------------------------------------------------------- //
// Fields:

/// True while the slot holds a stream.
active: bool = false,
/// The connection of the stream, so one stream ID on two connections never mixes.
cid: ConnId = .{},
/// The stream ID.
stream_id: u64 = 0,
/// Stream bytes at their own offsets. Only the contiguous prefix is read.
buf: []u8 = &.{},
/// One bit per byte of `buf`: which bytes arrived.
present: std.bit_set.DynamicBitSetUnmanaged = .{},
/// Length of the contiguous prefix from offset 0.
covered: usize = 0,
/// The stream length the FIN frame declared, null before it.
final_size: ?u64 = null,
/// Stream bytes that did not fit `buf`, an at least count.
dropped: u64 = 0,
/// The highest offset any frame reached, what the client's credit is held to.
reached: u64 = 0,
/// The cumulative MAX_STREAM_DATA granted, 0 before the first grant.
granted: u64 = 0,
/// When the last frame arrived, in monotonic microseconds.
last_us: u64 = 0,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Take one frame's bytes at their offset, counting what does not fit as dropped.
///
/// Param:
/// offset - u64 (the stream offset)
/// data - []const u8 (the stream bytes)
///
/// Return:
/// - void
pub fn insert(self: *Self, offset: u64, data: []const u8) void {
    if (offset >= self.buf.len) {
        self.dropped += data.len;

        return;
    }

    const start: usize = @intCast(offset);
    const kept = @min(data.len, self.buf.len - start);
    self.dropped += data.len - kept;
    if (kept == 0) return;

    @memcpy(self.buf[start..][0..kept], data[0..kept]);
    self.present.setRangeValue(.{
        .start = start,
        .end = start + kept,
    }, true);

    while (self.covered < self.buf.len and self.present.isSet(self.covered)) self.covered += 1;
}

/// Extend the client's stream credit before it runs out (RFC 9000 4.2, 19.10).
///
/// Note:
/// - Without it a request past the handshake allowance deadlocks: the client waits
///   for credit, the engine for the rest of the request.
/// - Credit follows how far the stream reached, not what the slot kept, so a body
///   past the slot can still finish and be answered short.
///
/// Param:
/// window - u64 (credit kept ahead of the client, flight.INITIAL_MAX_STREAM_DATA)
///
/// Return:
/// - ?u64 (the new cumulative limit, null while the grant has room)
pub fn replenishStreamData(self: *Self, window: u64) ?u64 {
    if (self.granted == 0) self.granted = window;
    if (self.reached + window / 2 < self.granted) return null;

    self.granted = self.reached + window;

    return self.granted;
}

/// Whether the stream ended and every byte the slot can hold arrived.
///
/// Return:
/// - bool (true when ready to serve)
pub fn complete(self: *const Self) bool {
    const final = self.final_size orelse return false;
    const wanted: u64 = @min(final, @as(u64, self.buf.len));

    return self.covered >= wanted;
}

/// Clear back to idle, keeping the buffers. `present` says which bytes count.
///
/// Return:
/// - void
pub fn clear(self: *Self) void {
    self.active = false;
    self.cid = .{};
    self.stream_id = 0;
    self.present.unsetAll();
    self.covered = 0;
    self.final_size = null;
    self.dropped = 0;
    self.reached = 0;
    self.granted = 0;
    self.last_us = 0;
}

/// The assembled bytes: the contiguous prefix.
///
/// Return:
/// - []const u8 (a view into the slot)
pub fn assembled(self: *const Self) []const u8 {
    return self.buf[0..self.covered];
}

/// The assembled bytes to write into, for joining a split body in place.
///
/// Return:
/// - []u8 (a view into the slot)
pub fn assembledMutable(self: *Self) []u8 {
    return self.buf[0..self.covered];
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testSlot(buf: []u8) !Self {
    return .{
        .active = true,
        .buf = buf,
        .present = try std.bit_set.DynamicBitSetUnmanaged.initEmpty(
            std.testing.allocator,
            buf.len,
        ),
    };
}

test "zix http3 h3 reassembly: PendingStream, insert grows the contiguous prefix" {
    var buf: [16]u8 = undefined;
    var slot = try testSlot(&buf);
    defer slot.present.deinit(std.testing.allocator);
    slot.insert(0, "HEAD");
    slot.insert(4, "BODY");

    try std.testing.expectEqualStrings("HEADBODY", slot.assembled());
}

test "zix http3 h3 reassembly: PendingStream, a gap holds the prefix back" {
    var buf: [16]u8 = undefined;
    var slot = try testSlot(&buf);
    defer slot.present.deinit(std.testing.allocator);
    slot.insert(4, "BODY");

    try std.testing.expectEqual(@as(usize, 0), slot.covered);
}

test "zix http3 h3 reassembly: PendingStream, bytes past the buffer are dropped" {
    var buf: [4]u8 = undefined;
    var slot = try testSlot(&buf);
    defer slot.present.deinit(std.testing.allocator);
    slot.insert(2, "abcd");
    slot.insert(1 << 40, "xy");

    try std.testing.expectEqual(@as(u64, 4), slot.dropped);
}

test "zix http3 h3 reassembly: PendingStream, complete needs FIN and the prefix" {
    var buf: [16]u8 = undefined;
    var slot = try testSlot(&buf);
    defer slot.present.deinit(std.testing.allocator);
    slot.insert(0, "HEAD");
    try std.testing.expect(!slot.complete());

    slot.final_size = 4;
    try std.testing.expect(slot.complete());
}

test "zix http3 h3 reassembly: PendingStream, replenishStreamData grants past half the window" {
    var slot: Self = .{};
    slot.reached = 100;
    try std.testing.expect(slot.replenishStreamData(1024) == null);

    slot.reached = 600;
    try std.testing.expectEqual(@as(u64, 600 + 1024), slot.replenishStreamData(1024).?);
}

test "zix http3 h3 reassembly: PendingStream, clear returns the slot to idle" {
    var buf: [16]u8 = undefined;
    var slot = try testSlot(&buf);
    defer slot.present.deinit(std.testing.allocator);
    slot.insert(0, "HEAD");
    slot.clear();

    try std.testing.expect(!slot.active);
    try std.testing.expectEqual(@as(usize, 0), slot.assembled().len);
    try std.testing.expect(!slot.present.isSet(0));
}

