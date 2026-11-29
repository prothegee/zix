//! ZIX Http3 h3 qpack DynamicTable
//!
//! ### file: src/zix/udp/http3/h3/qpack/DynamicTable.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The QPACK dynamic table (RFC 9204 3.2): a bounded store of up to 64 entries,
//! oldest first, evicted from the oldest end.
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
const qpack_dynamic = @import("qpack_dynamic.zig");
const DynEntry = @import("DynEntry.zig");

// --------------------------------------------------------- //
// Fields:

/// The table capacity in bytes.
capacity: usize,
/// The entries, oldest first. Only the first `count` are set.
items: [64]DynEntry = undefined,
/// The live entry count.
count: usize = 0,
/// The summed entry sizes.
size: usize = 0,
/// Every insert so far, the next absolute index.
inserts: u64 = 0,

const Self = @This();

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// An entry larger than the capacity, or a 65th live entry:
    /// QPACK_ENCODER_STREAM_ERROR
    ZixHttp3_DynamicTable_EncoderStreamError,
};

/// Insert an entry, evicting from the oldest end first (RFC 9204 3.2.2).
///
/// Note:
/// - A capacity above 2048 bytes can hold more than the 64 slots. The 65th live
///   entry is refused instead of written past the array.
///
/// Param:
/// name - []const u8 (the entry name)
/// value - []const u8 (the entry value)
///
/// Return:
/// - void
/// - Error.ZixHttp3_DynamicTable_EncoderStreamError when it cannot fit
pub fn insert(self: *Self, name: []const u8, value: []const u8) Error!void {
    const need = qpack_dynamic.entrySize(name, value);
    if (need > self.capacity) return Error.ZixHttp3_DynamicTable_EncoderStreamError;

    while (self.size + need > self.capacity) self.evictOldest();
    if (self.count == self.items.len) return Error.ZixHttp3_DynamicTable_EncoderStreamError;

    self.items[self.count] = .{
        .name = name,
        .value = value,
    };
    self.count += 1;
    self.size += need;
    self.inserts += 1;
}

/// Evict the oldest entry (RFC 9204 3.2.2). An empty table is left as is.
///
/// Return:
/// - void
pub fn evictOldest(self: *Self) void {
    if (self.count == 0) return;

    const gone = qpack_dynamic.entrySize(self.items[0].name, self.items[0].value);
    std.mem.copyForwards(DynEntry, self.items[0 .. self.count - 1], self.items[1..self.count]);
    self.count -= 1;
    self.size -= gone;
}

/// Change the capacity, evicting until the size fits (RFC 9204 3.2.2). 0 clears.
///
/// Param:
/// new_capacity - usize (the capacity in bytes)
///
/// Return:
/// - void
pub fn setCapacity(self: *Self, new_capacity: usize) void {
    self.capacity = new_capacity;
    while (self.size > self.capacity) self.evictOldest();
}

/// The absolute index of the oldest live entry (RFC 9204 3.2.4).
///
/// Return:
/// - u64 (inserts minus live count)
pub fn oldestAbsoluteIndex(self: *const Self) u64 {
    return self.inserts - self.count;
}

/// MaxEntries for the capacity (RFC 9204 4.5.1.1): floor(capacity / 32).
///
/// Return:
/// - u64 (the entry bound)
pub fn maxEntries(self: *const Self) u64 {
    return self.capacity / qpack_dynamic.ENTRY_OVERHEAD;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 h3 qpack: DynamicTable, insert counts the size" {
    var table: Self = .{
        .capacity = 76,
    };
    try table.insert("foo", "bar");

    try std.testing.expectEqual(@as(usize, 38), table.size);
    try std.testing.expectEqual(@as(usize, 1), table.count);
    try std.testing.expectEqual(@as(u64, 0), table.oldestAbsoluteIndex());
}

test "zix http3 h3 qpack: DynamicTable, a full table evicts the oldest" {
    var table: Self = .{
        .capacity = 76,
    };
    try table.insert("foo", "bar");
    try table.insert("baz", "qux");
    try table.insert("abc", "def");

    try std.testing.expectEqual(@as(usize, 2), table.count);
    try std.testing.expectEqualStrings("baz", table.items[0].name);
    try std.testing.expectEqual(@as(u64, 1), table.oldestAbsoluteIndex());
    try std.testing.expectEqual(@as(u64, 3), table.inserts);
}

test "zix http3 h3 qpack: DynamicTable, an entry past the capacity is EncoderStreamError" {
    var table: Self = .{
        .capacity = 76,
    };
    const long: [30]u8 = @splat('a');

    try std.testing.expectError(
        Error.ZixHttp3_DynamicTable_EncoderStreamError,
        table.insert(&long, &long),
    );
}

test "zix http3 h3 qpack: DynamicTable, a 65th live entry is EncoderStreamError" {
    var table: Self = .{
        .capacity = 4096,
    };
    for (0..64) |_| try table.insert("", "");

    try std.testing.expectError(
        Error.ZixHttp3_DynamicTable_EncoderStreamError,
        table.insert("", ""),
    );
    try std.testing.expectEqual(@as(usize, 64), table.count);
}

test "zix http3 h3 qpack: DynamicTable, setCapacity evicts down to the new size" {
    var table: Self = .{
        .capacity = 76,
    };
    try table.insert("foo", "bar");
    try table.insert("baz", "qux");

    table.setCapacity(38);
    try std.testing.expectEqual(@as(usize, 1), table.count);
    table.setCapacity(0);
    try std.testing.expectEqual(@as(usize, 0), table.count);
    try std.testing.expectEqual(@as(usize, 0), table.size);
}

test "zix http3 h3 qpack: DynamicTable, evictOldest on an empty table is a no-op" {
    var table: Self = .{
        .capacity = 76,
    };
    table.evictOldest();

    try std.testing.expectEqual(@as(usize, 0), table.count);
}

test "zix http3 h3 qpack: DynamicTable, maxEntries is capacity over 32" {
    const table: Self = .{
        .capacity = 100,
    };

    try std.testing.expectEqual(@as(u64, 3), table.maxEntries());
}

