//! ZIX Http3 quic demux
//!
//! ### file: src/zix/udp/http3/quic/demux.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The connection ID demux: a fixed capacity table keyed by Destination Connection
//! ID with an open addressing index, owned by one recv worker.
//!
//! ### note:
//!
//! Every datagram is demuxed by its DCID, so the index keeps find O(1). The hash
//! seed is fixed, as in the old tree.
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

/// A QUIC connection ID.
pub const ConnId = @import("ConnId.zig");

/// A fixed capacity table of `T` keyed by connection ID.
///
/// Note:
/// - No allocation: `put` returns null when full, the caller picks the admission
///   policy. The index is twice the capacity (load 0.5), so one value can hold
///   two IDs (the client DCID and our SCID alias).
/// - A removed bucket becomes a tombstone that probes walk past and inserts reuse.
///   The index is cleared when the table empties.
///
/// Param:
/// T - type (the stored value)
/// capacity - usize (the value slots)
///
/// Return:
/// - type (the table)
pub fn Table(comptime T: type, comptime capacity: usize) type {
    return struct {
        values: [capacity]T = undefined,
        /// Which value slots hold a live entry.
        occupied: [capacity]bool = @splat(false),
        /// The live entry count.
        count: usize = 0,
        /// The ID of each index bucket.
        keys: [INDEX_SLOTS]ConnId = undefined,
        /// Value index + 1 per bucket: 0 empty, TOMBSTONE removed.
        slots: [INDEX_SLOTS]u32 = @splat(0),

        const Self = @This();

        const INDEX_SLOTS = capacity * 2;

        /// A removed bucket. Distinct from every value index + 1 (at most capacity).
        const TOMBSTONE: u32 = std.math.maxInt(u32);

        fn bucketOf(id: *const ConnId) usize {
            return @intCast(std.hash.Wyhash.hash(0, id.slice()) % INDEX_SLOTS);
        }

        /// Place `id -> slot` at the first empty or tombstone bucket of its chain.
        /// Callers insert fresh, unique IDs only, so a reused tombstone never shadows
        /// an equal key further down. False when every bucket is live.
        fn insertKey(self: *Self, id: ConnId, slot: usize) bool {
            var bucket = bucketOf(&id);
            var probes: usize = 0;
            while (self.slots[bucket] != 0 and self.slots[bucket] != TOMBSTONE) {
                probes += 1;
                if (probes == INDEX_SLOTS) return false;

                bucket = (bucket + 1) % INDEX_SLOTS;
            }

            self.keys[bucket] = id;
            self.slots[bucket] = @intCast(slot + 1);

            return true;
        }

        /// The first free value slot. Linear, it runs once per new connection.
        fn freeSlot(self: *Self) ?usize {
            return std.mem.indexOfScalar(bool, &self.occupied, false);
        }

        fn slotOf(self: *Self, value: *const T) usize {
            return (@intFromPtr(value) - @intFromPtr(&self.values[0])) / @sizeOf(T);
        }

        /// The value slots, so a worker can walk its live entries with `at`.
        pub const SLOT_CAPACITY = capacity;

        /// Find the value of `id`.
        ///
        /// Param:
        /// id - *const ConnId (the ID)
        ///
        /// Return:
        /// - ?*T (the value, null when absent)
        pub fn find(self: *Self, id: *const ConnId) ?*T {
            var bucket = bucketOf(id);
            var probes: usize = 0;
            while (self.slots[bucket] != 0 and probes < INDEX_SLOTS) : (probes += 1) {
                const slot = self.slots[bucket];
                const hit = slot != TOMBSTONE and self.keys[bucket].eql(id);
                if (hit) return &self.values[slot - 1];

                bucket = (bucket + 1) % INDEX_SLOTS;
            }

            return null;
        }

        /// Insert a value under `id`.
        ///
        /// Param:
        /// id - ConnId (a fresh ID)
        /// value - T (the value)
        ///
        /// Return:
        /// - ?*T (the stored value, null when the table is full)
        pub fn put(self: *Self, id: ConnId, value: T) ?*T {
            if (self.count >= capacity) return null;

            const slot = self.freeSlot() orelse return null;
            if (!self.insertKey(id, slot)) return null;

            self.values[slot] = value;
            self.occupied[slot] = true;
            self.count += 1;

            return &self.values[slot];
        }

        /// The live value in `slot`. Removing the current entry mid walk is safe.
        ///
        /// Param:
        /// slot - usize (0 to SLOT_CAPACITY - 1)
        ///
        /// Return:
        /// - ?*T (the value, null when the slot is free)
        pub fn at(self: *Self, slot: usize) ?*T {
            return if (self.occupied[slot]) &self.values[slot] else null;
        }

        /// Add a second ID for an existing entry, e.g. our SCID for a connection
        /// keyed by the client's original DCID.
        ///
        /// Note:
        /// - Nothing is added when every index bucket is live.
        ///
        /// Param:
        /// id - ConnId (a fresh ID)
        /// value - *const T (an entry of this table)
        ///
        /// Return:
        /// - void
        pub fn addAlias(self: *Self, id: ConnId, value: *const T) void {
            _ = self.insertKey(id, self.slotOf(value));
        }

        /// Remove the entry of `id` and tombstone every bucket that points at it, so
        /// no ID of it resolves afterwards.
        ///
        /// Param:
        /// id - *const ConnId (any ID of the entry)
        ///
        /// Return:
        /// - bool (true when an entry was removed, false when absent)
        pub fn remove(self: *Self, id: *const ConnId) bool {
            const target = self.find(id) orelse return false;
            const slot: u32 = @intCast(self.slotOf(target));

            for (&self.slots) |*bucket_slot| {
                const live = bucket_slot.* != 0 and bucket_slot.* != TOMBSTONE;
                if (live and bucket_slot.* - 1 == slot) bucket_slot.* = TOMBSTONE;
            }

            self.occupied[slot] = false;
            self.count -= 1;

            if (self.count == 0) self.slots = @splat(0);

            return true;
        }
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testId(entry: usize) ConnId {
    return ConnId.fromSlice(&[_]u8{ @intCast(entry), 0x5a });
}

test "zix http3 quic: demux, put then find returns each value" {
    var table: Table(u32, 4) = .{};
    const id1 = ConnId.fromSlice(&[_]u8{ 0xaa, 0xbb });
    const id2 = ConnId.fromSlice(&[_]u8{ 0xcc, 0xdd });
    _ = table.put(id1, 100);
    _ = table.put(id2, 200);

    try std.testing.expectEqual(@as(u32, 100), table.find(&id1).?.*);
    try std.testing.expectEqual(@as(u32, 200), table.find(&id2).?.*);
    try std.testing.expect(table.find(&ConnId.fromSlice(&[_]u8{0xff})) == null);
}

test "zix http3 quic: demux, finds every entry at capacity" {
    var table: Table(u32, 64) = .{};
    for (0..64) |entry| {
        try std.testing.expect(table.put(testId(entry), @intCast(entry * 7)) != null);
    }

    for (0..64) |entry| {
        const want: u32 = @intCast(entry * 7);
        try std.testing.expectEqual(want, table.find(&testId(entry)).?.*);
    }
}

test "zix http3 quic: demux, put past the capacity is null" {
    var table: Table(u32, 64) = .{};
    for (0..64) |entry| _ = table.put(testId(entry), 0);
    const overflow = ConnId.fromSlice(&[_]u8{ 0xff, 0xff });

    try std.testing.expect(table.put(overflow, 1) == null);
    try std.testing.expect(table.find(&overflow) == null);
}

test "zix http3 quic: demux, addAlias resolves a second ID to the same entry" {
    var table: Table(u32, 4) = .{};
    const dcid = ConnId.fromSlice(&[_]u8{ 0x01, 0x02 });
    const scid = ConnId.fromSlice(&[_]u8{ 0x09, 0x08, 0x07 });
    table.addAlias(scid, table.put(dcid, 4242).?);

    try std.testing.expectEqual(@as(u32, 4242), table.find(&scid).?.*);
    try std.testing.expect(table.find(&dcid) == table.find(&scid));
}

test "zix http3 quic: demux, remove drops the entry and its alias" {
    var table: Table(u32, 8) = .{};
    const dcid = ConnId.fromSlice(&[_]u8{ 0x01, 0x02 });
    const scid = ConnId.fromSlice(&[_]u8{ 0x09, 0x08, 0x07 });
    const other = ConnId.fromSlice(&[_]u8{0x55});
    table.addAlias(scid, table.put(dcid, 4242).?);
    _ = table.put(other, 7).?;

    try std.testing.expect(table.remove(&dcid));
    try std.testing.expect(table.find(&dcid) == null);
    try std.testing.expect(table.find(&scid) == null);
    try std.testing.expectEqual(@as(u32, 7), table.find(&other).?.*);
    try std.testing.expectEqual(@as(usize, 1), table.count);
}

test "zix http3 quic: demux, remove of an absent ID is false" {
    var table: Table(u32, 8) = .{};
    const dcid = ConnId.fromSlice(&[_]u8{ 0x01, 0x02 });
    _ = table.put(dcid, 1).?;
    _ = table.remove(&dcid);

    try std.testing.expect(!table.remove(&dcid));
    try std.testing.expectEqual(@as(usize, 0), table.count);
}

test "zix http3 quic: demux, a freed slot is reused on the next put" {
    var table: Table(u32, 2) = .{};
    const a = ConnId.fromSlice(&[_]u8{0x01});
    const b = ConnId.fromSlice(&[_]u8{0x02});
    const c = ConnId.fromSlice(&[_]u8{0x03});
    _ = table.put(a, 1).?;
    _ = table.put(b, 2).?;
    try std.testing.expect(table.put(c, 3) == null);

    try std.testing.expect(table.remove(&a));
    try std.testing.expect(table.put(c, 3) != null);
    try std.testing.expectEqual(@as(u32, 3), table.find(&c).?.*);
    try std.testing.expectEqual(@as(u32, 2), table.find(&b).?.*);
}

test "zix http3 quic: demux, a removed entry keeps its probe chain intact" {
    var table: Table(u32, 64) = .{};
    for (0..64) |entry| _ = table.put(testId(entry), @intCast(entry));

    var entry: usize = 0;
    while (entry < 64) : (entry += 2) try std.testing.expect(table.remove(&testId(entry)));

    for (0..64) |probe| {
        const found = table.find(&testId(probe));
        if (probe % 2 == 0) {
            try std.testing.expect(found == null);
        } else {
            try std.testing.expectEqual(@as(u32, @intCast(probe)), found.?.*);
        }
    }
}

test "zix http3 quic: demux, an emptied table clears its tombstones" {
    var table: Table(u32, 64) = .{};
    for (0..64) |entry| _ = table.put(testId(entry), 0);
    for (0..64) |entry| _ = table.remove(&testId(entry));

    try std.testing.expectEqual(@as(usize, 0), table.count);
    try std.testing.expect(std.mem.allEqual(u32, &table.slots, 0));
    try std.testing.expect(table.put(testId(0x77), 999) != null);
}

test "zix http3 quic: demux, at walks the live slots only" {
    const Small = Table(u32, 4);
    var table: Small = .{};
    const a = ConnId.fromSlice(&[_]u8{0x01});
    _ = table.put(a, 10).?;
    _ = table.put(ConnId.fromSlice(&[_]u8{0x02}), 20).?;
    _ = table.remove(&a);

    var seen: u32 = 0;
    var live: usize = 0;
    for (0..Small.SLOT_CAPACITY) |slot| {
        if (table.at(slot)) |value| {
            seen = value.*;
            live += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 1), live);
    try std.testing.expectEqual(@as(u32, 20), seen);
}

test "zix http3 quic: demux, addAlias on a full index adds nothing" {
    var table: Table(u32, 1) = .{};
    const stored = table.put(ConnId.fromSlice("a"), 1).?;
    table.addAlias(ConnId.fromSlice("b"), stored);
    table.addAlias(ConnId.fromSlice("c"), stored);

    try std.testing.expect(table.find(&ConnId.fromSlice("c")) == null);
    try std.testing.expectEqual(@as(u32, 1), table.find(&ConnId.fromSlice("b")).?.*);
}

