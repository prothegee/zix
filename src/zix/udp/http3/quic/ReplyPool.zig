//! ZIX Http3 quic ReplyPool
//!
//! ### file: src/zix/udp/http3/quic/ReplyPool.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Copies of the coalesced 1-RTT packets a worker sent and the client did not
//! acknowledge yet, so a lost one can go out again.
//!
//! ### note:
//!
//! A small body may sit in a handler scratch the next request overwrites, so the
//! packet payload is copied, never referenced. The slab is not touched before a
//! slot is used, so an idle worker keeps it out of resident memory.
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

/// The payload bytes, slot_bytes per slot.
slab: []u8 = &.{},
/// The payload length of each slot.
lens: []u16 = &.{},
/// The free slots, the first free_count entries are valid.
free: []u16 = &.{},
/// How many slots are free.
free_count: usize = 0,
/// The bytes of one slot.
slot_bytes: usize = 0,

const Self = @This();

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The slab or its bookkeeping could not be allocated
    ZixHttp3_ReplyPool_OutOfMemory,
};

/// Slots of one worker, shared by its connections.
pub const DEFAULT_SLOTS: u16 = 1024;

/// Open a pool of `slots` payload copies.
///
/// Param:
/// allocator - std.mem.Allocator (owns the pool memory)
/// slots - u16 (payloads held at once)
/// slot_bytes - u16 (the largest payload)
///
/// Return:
/// - Self (deinit with the same allocator)
/// - Error.ZixHttp3_ReplyPool_OutOfMemory
pub fn init(allocator: std.mem.Allocator, slots: u16, slot_bytes: u16) Error!Self {
    const slab = allocator.alloc(u8, @as(usize, slots) * slot_bytes) catch |err| switch (err) {
        error.OutOfMemory => return Error.ZixHttp3_ReplyPool_OutOfMemory,
    };
    errdefer allocator.free(slab);

    const lens = allocator.alloc(u16, slots) catch |err| switch (err) {
        error.OutOfMemory => return Error.ZixHttp3_ReplyPool_OutOfMemory,
    };
    errdefer allocator.free(lens);

    const free = allocator.alloc(u16, slots) catch |err| switch (err) {
        error.OutOfMemory => return Error.ZixHttp3_ReplyPool_OutOfMemory,
    };
    for (free, 0..) |*slot, index| slot.* = @intCast(slots - 1 - index);

    return .{
        .slab = slab,
        .lens = lens,
        .free = free,
        .free_count = slots,
        .slot_bytes = slot_bytes,
    };
}

/// Free the pool memory.
///
/// Param:
/// allocator - std.mem.Allocator (the init allocator)
///
/// Return:
/// - void
pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
    allocator.free(self.slab);
    allocator.free(self.lens);
    allocator.free(self.free);
    self.* = .{};
}

/// Copy a payload into a free slot.
///
/// Param:
/// payload - []const u8 (the packet frames)
///
/// Return:
/// - ?u16 (the slot, null when none is free or the payload is too long)
pub fn hold(self: *Self, payload: []const u8) ?u16 {
    if (self.free_count == 0 or payload.len > self.slot_bytes) return null;

    self.free_count -= 1;
    const slot = self.free[self.free_count];
    @memcpy(self.slab[slot * self.slot_bytes ..][0..payload.len], payload);
    self.lens[slot] = @intCast(payload.len);

    return slot;
}

/// The payload held in `slot`.
///
/// Param:
/// slot - u16 (a held slot)
///
/// Return:
/// - []const u8 (a view into the slab, valid until release)
pub fn get(self: *const Self, slot: u16) []const u8 {
    return self.slab[slot * self.slot_bytes ..][0..self.lens[slot]];
}

/// Give a slot back.
///
/// Param:
/// slot - u16 (a held slot, released once)
///
/// Return:
/// - void
pub fn release(self: *Self, slot: u16) void {
    self.free[self.free_count] = slot;
    self.free_count += 1;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: ReplyPool, hold copies the payload" {
    var pool = try Self.init(std.testing.allocator, 2, 8);
    defer pool.deinit(std.testing.allocator);
    var payload = "first".*;

    const slot = pool.hold(&payload).?;
    @memset(&payload, 'x');

    try std.testing.expectEqualStrings("first", pool.get(slot));
}

test "zix http3 quic: ReplyPool, a full pool holds nothing more" {
    var pool = try Self.init(std.testing.allocator, 2, 8);
    defer pool.deinit(std.testing.allocator);
    const first = pool.hold("a").?;
    const second = pool.hold("b").?;

    try std.testing.expect(first != second);
    try std.testing.expect(pool.hold("c") == null);
}

test "zix http3 quic: ReplyPool, a released slot is reused" {
    var pool = try Self.init(std.testing.allocator, 1, 8);
    defer pool.deinit(std.testing.allocator);
    const slot = pool.hold("a").?;

    pool.release(slot);

    try std.testing.expectEqual(slot, pool.hold("b").?);
    try std.testing.expectEqualStrings("b", pool.get(slot));
}

test "zix http3 quic: ReplyPool, a payload past the slot size is refused" {
    var pool = try Self.init(std.testing.allocator, 1, 4);
    defer pool.deinit(std.testing.allocator);

    try std.testing.expect(pool.hold("12345") == null);
    try std.testing.expect(pool.hold("1234") != null);
}

test "zix http3 quic: ReplyPool, every failed allocation is OutOfMemory" {
    for (0..3) |index| {
        var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{
            .fail_index = index,
        });

        const opened = Self.init(failing.allocator(), 2, 8);
        try std.testing.expectError(Error.ZixHttp3_ReplyPool_OutOfMemory, opened);
    }
}

