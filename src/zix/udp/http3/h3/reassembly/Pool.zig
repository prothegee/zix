//! ZIX Http3 h3 reassembly Pool
//!
//! ### file: src/zix/udp/http3/h3/reassembly/Pool.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The worker's pool of request streams being assembled. A slot is found or opened
//! per stream, filled frame by frame, and released once served.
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
const reassembly = @import("reassembly.zig");
const ConnId = @import("../../quic/ConnId.zig");
const PendingStream = @import("PendingStream.zig");
const Feed = @import("feed.zig").Feed;

// --------------------------------------------------------- //
// Fields:

/// The slots, empty for a pool that holds nothing.
slots: []PendingStream = &.{},

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// The slot already assembling this stream.
fn find(self: *Self, cid: *const ConnId, stream_id: u64) ?*PendingStream {
    for (self.slots) |*slot| {
        if (slot.active and slot.stream_id == stream_id and slot.cid.eql(cid)) return slot;
    }

    return null;
}

/// A slot for a new stream: a free one, else the oldest stale one, else (for a
/// frame carrying the request head) the oldest one holding no usable bytes.
///
/// Note:
/// - The last choice keeps a busy pool serving: refused clients keep sending body
///   only frames, which hold slots that never complete.
fn open(
    self: *Self,
    now_us: u64,
    cid: *const ConnId,
    stream_id: u64,
    carries_head: bool,
) ?*PendingStream {
    var stale: ?*PendingStream = null;
    var orphan: ?*PendingStream = null;

    for (self.slots) |*slot| {
        if (!slot.active) return claim(slot, cid, stream_id);

        if (now_us -| slot.last_us >= reassembly.STALE_US) {
            if (stale == null or slot.last_us < stale.?.last_us) stale = slot;

            continue;
        }

        if (carries_head and slot.covered == 0) {
            if (orphan == null or slot.last_us < orphan.?.last_us) orphan = slot;
        }
    }

    const slot = stale orelse orphan orelse return null;

    return claim(slot, cid, stream_id);
}

/// Hand a slot to a stream, cleared and stamped.
fn claim(slot: *PendingStream, cid: *const ConnId, stream_id: u64) *PendingStream {
    slot.clear();
    slot.active = true;
    slot.cid = cid.*;
    slot.stream_id = stream_id;

    return slot;
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The slots or their buffers could not be allocated
    ZixHttp3_Pool_OutOfMemory,
};

/// Open a pool of `streams` slots of `stream_bytes` each.
///
/// Note:
/// - 0 streams opens a pool that holds nothing, a split request is refused.
/// - `stream_bytes` is raised to MIN_STREAM_BYTES, so a slot fits a HEADERS frame.
///
/// Param:
/// allocator - std.mem.Allocator (owns the slots for the pool's life)
/// streams - usize (max_pending_request_streams)
/// stream_bytes - usize (max_request_stream_bytes)
///
/// Return:
/// - Self (deinit with the same allocator)
/// - Error.ZixHttp3_Pool_OutOfMemory
pub fn init(allocator: std.mem.Allocator, streams: usize, stream_bytes: usize) Error!Self {
    if (streams == 0) return .{};

    const bytes = @max(stream_bytes, reassembly.MIN_STREAM_BYTES);
    const slots = allocator.alloc(PendingStream, streams) catch |err| switch (err) {
        error.OutOfMemory => return Error.ZixHttp3_Pool_OutOfMemory,
    };
    errdefer allocator.free(slots);

    var opened: usize = 0;
    errdefer for (slots[0..opened]) |*slot| {
        allocator.free(slot.buf);
        slot.present.deinit(allocator);
    };

    while (opened < slots.len) : (opened += 1) {
        const buf = allocator.alloc(u8, bytes) catch |err| switch (err) {
            error.OutOfMemory => return Error.ZixHttp3_Pool_OutOfMemory,
        };
        errdefer allocator.free(buf);

        const Bits = std.bit_set.DynamicBitSetUnmanaged;
        const present = Bits.initEmpty(allocator, bytes) catch |err| switch (err) {
            error.OutOfMemory => return Error.ZixHttp3_Pool_OutOfMemory,
        };
        slots[opened] = .{
            .buf = buf,
            .present = present,
        };
    }

    return .{
        .slots = slots,
    };
}

/// Give every slot back. Safe on a pool that holds nothing.
///
/// Param:
/// allocator - std.mem.Allocator (the init allocator)
///
/// Return:
/// - void
pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
    for (self.slots) |*slot| {
        allocator.free(slot.buf);
        slot.present.deinit(allocator);
    }

    allocator.free(self.slots);
    self.slots = &.{};
}

/// Take one client request stream frame.
///
/// Param:
/// now_us - u64 (monotonic microseconds)
/// cid - *const ConnId (the connection of the stream)
/// stream_id - u64 (the stream ID)
/// offset - u64 (where the bytes sit in the stream)
/// data - []const u8 (the stream bytes)
/// fin - bool (whether the frame ends the stream)
///
/// Return:
/// - Feed (ready, waiting, or refused)
pub fn feed(
    self: *Self,
    now_us: u64,
    cid: *const ConnId,
    stream_id: u64,
    offset: u64,
    data: []const u8,
    fin: bool,
) Feed {
    const carries_head = offset == 0;
    const slot = self.find(cid, stream_id) orelse
        self.open(now_us, cid, stream_id, carries_head) orelse
        return .refused;

    slot.last_us = now_us;
    slot.reached = @max(slot.reached, offset + data.len);
    slot.insert(offset, data);
    if (fin) slot.final_size = offset + data.len;

    if (slot.complete()) {
        return .{
            .ready = slot,
        };
    }

    return .{
        .waiting = slot,
    };
}

/// How many streams of a connection are still being assembled.
///
/// Param:
/// cid - *const ConnId (the connection)
///
/// Return:
/// - u64
pub fn heldBy(self: *const Self, cid: *const ConnId) u64 {
    var held: u64 = 0;
    for (self.slots) |*slot| held += @intFromBool(slot.active and slot.cid.eql(cid));

    return held;
}

/// Give a served stream's slot back.
///
/// Param:
/// slot - *PendingStream (a slot of this pool)
///
/// Return:
/// - void
pub fn release(self: *Self, slot: *PendingStream) void {
    _ = self;
    slot.clear();
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testCid(tag: u8) ConnId {
    return ConnId.fromSlice(&[_]u8{ tag, 1, 2, 3, 4, 5, 6, 7 });
}

fn testPool(streams: usize) Error!Self {
    return init(std.testing.allocator, streams, reassembly.DEFAULT_STREAM_BYTES);
}

fn testReady(outcome: Feed) !*PendingStream {
    return switch (outcome) {
        .ready => |slot| slot,
        .waiting, .refused => error.TestUnexpectedResult,
    };
}

test "zix http3 h3 reassembly: Pool, a body in a later packet joins its head" {
    var pool = try testPool(reassembly.DEFAULT_PENDING_STREAMS);
    defer pool.deinit(std.testing.allocator);
    const cid = testCid(0xaa);

    try std.testing.expect(pool.feed(1_000, &cid, 0, 0, "HEAD", false) == .waiting);
    const slot = try testReady(pool.feed(2_000, &cid, 0, 4, "BODY", true));

    try std.testing.expectEqualStrings("HEADBODY", slot.assembled());
    try std.testing.expectEqual(@as(u64, 0), slot.dropped);
    pool.release(slot);
    try std.testing.expect(!slot.active);
}

test "zix http3 h3 reassembly: Pool, bytes past a gap wait for it" {
    var pool = try testPool(reassembly.DEFAULT_PENDING_STREAMS);
    defer pool.deinit(std.testing.allocator);
    const cid = testCid(0xbb);

    try std.testing.expect(pool.feed(1_000, &cid, 0, 4, "BODY", true) == .waiting);
    const slot = try testReady(pool.feed(2_000, &cid, 0, 0, "HEAD", false));

    try std.testing.expectEqualStrings("HEADBODY", slot.assembled());
}

test "zix http3 h3 reassembly: Pool, a retransmitted frame is not doubled" {
    var pool = try testPool(reassembly.DEFAULT_PENDING_STREAMS);
    defer pool.deinit(std.testing.allocator);
    const cid = testCid(0xcc);
    _ = pool.feed(1_000, &cid, 0, 0, "HEAD", false);
    _ = pool.feed(1_100, &cid, 0, 0, "HEAD", false);
    const slot = try testReady(pool.feed(1_200, &cid, 0, 4, "BODY", true));

    try std.testing.expectEqualStrings("HEADBODY", slot.assembled());
}

test "zix http3 h3 reassembly: Pool, one stream ID on two connections stays apart" {
    var pool = try testPool(reassembly.DEFAULT_PENDING_STREAMS);
    defer pool.deinit(std.testing.allocator);
    const first = testCid(0x01);
    const second = testCid(0x02);
    _ = pool.feed(1_000, &first, 0, 0, "AAAA", false);
    _ = pool.feed(1_000, &second, 0, 0, "BBBB", false);

    const first_slot = try testReady(pool.feed(1_100, &first, 0, 4, "1111", true));
    try std.testing.expectEqualStrings("AAAA1111", first_slot.assembled());
    const second_slot = try testReady(pool.feed(1_100, &second, 0, 4, "2222", true));
    try std.testing.expectEqualStrings("BBBB2222", second_slot.assembled());
}

test "zix http3 h3 reassembly: Pool, a body past the slot is cut and counted" {
    var pool = try testPool(reassembly.DEFAULT_PENDING_STREAMS);
    defer pool.deinit(std.testing.allocator);
    const cid = testCid(0xdd);
    const body: [reassembly.DEFAULT_STREAM_BYTES]u8 = @splat('z');
    _ = pool.feed(1_000, &cid, 0, 0, "H", false);
    const slot = try testReady(pool.feed(1_100, &cid, 0, 1, &body, true));

    try std.testing.expectEqual(
        @as(usize, reassembly.DEFAULT_STREAM_BYTES),
        slot.assembled().len,
    );
    try std.testing.expectEqual(@as(u64, 1), slot.dropped);
}

test "zix http3 h3 reassembly: Pool, a configured slot size holds a larger body" {
    var pool = try init(std.testing.allocator, 2, reassembly.DEFAULT_STREAM_BYTES * 4);
    defer pool.deinit(std.testing.allocator);
    const cid = testCid(0xd1);
    const body: [reassembly.DEFAULT_STREAM_BYTES * 2]u8 = @splat('z');
    _ = pool.feed(1_000, &cid, 0, 0, "H", false);
    const slot = try testReady(pool.feed(1_100, &cid, 0, 1, &body, true));

    try std.testing.expectEqual(@as(usize, 1 + body.len), slot.assembled().len);
    try std.testing.expectEqual(@as(u64, 0), slot.dropped);
}

test "zix http3 h3 reassembly: Pool, a slot size below the minimum is raised" {
    var pool = try init(std.testing.allocator, 1, 8);
    defer pool.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, reassembly.MIN_STREAM_BYTES), pool.slots[0].buf.len);
}

test "zix http3 h3 reassembly: Pool, no pending streams refuses every stream" {
    var pool = try init(std.testing.allocator, 0, reassembly.DEFAULT_STREAM_BYTES);
    defer pool.deinit(std.testing.allocator);
    const cid = testCid(0xd2);

    try std.testing.expect(pool.feed(1_000, &cid, 0, 0, "HEAD", false) == .refused);
}

test "zix http3 h3 reassembly: Pool, a new stream is refused while every slot moves" {
    var pool = try testPool(4);
    defer pool.deinit(std.testing.allocator);
    const cid = testCid(0xee);

    var stream_id: u64 = 0;
    while (stream_id < 16) : (stream_id += 4) {
        try std.testing.expect(pool.feed(1_000, &cid, stream_id, 0, "HEAD", false) == .waiting);
    }

    try std.testing.expect(pool.feed(1_000, &cid, stream_id, 0, "HEAD", false) == .refused);
}

test "zix http3 h3 reassembly: Pool, a stale slot is taken after STALE_US" {
    var pool = try testPool(1);
    defer pool.deinit(std.testing.allocator);
    const cid = testCid(0xe1);
    _ = pool.feed(1_000, &cid, 0, 0, "HEAD", false);
    const later = 1_000 + reassembly.STALE_US;

    try std.testing.expect(pool.feed(later, &cid, 4, 0, "HEAD", false) == .waiting);
    try std.testing.expect(pool.find(&cid, 0) == null);
}

test "zix http3 h3 reassembly: Pool, the credit grows ahead of the stream" {
    var pool = try testPool(1);
    defer pool.deinit(std.testing.allocator);
    const cid = testCid(0xf0);
    const body: [256]u8 = @splat('z');
    const slot = switch (pool.feed(1_000, &cid, 0, 0, &body, false)) {
        .waiting => |waiting| waiting,
        .ready, .refused => return error.TestUnexpectedResult,
    };
    try std.testing.expect(slot.replenishStreamData(1024) == null);

    _ = pool.feed(1_100, &cid, 0, body.len, &body, false);
    _ = pool.feed(1_200, &cid, 0, body.len * 2, &body, false);
    try std.testing.expectEqual(@as(u64, body.len * 3 + 1024), slot.replenishStreamData(1024).?);
}

test "zix http3 h3 reassembly: Pool, the credit follows what the client sent" {
    var pool = try init(std.testing.allocator, 1, reassembly.MIN_STREAM_BYTES);
    defer pool.deinit(std.testing.allocator);
    const cid = testCid(0xf1);
    const body: [reassembly.MIN_STREAM_BYTES]u8 = @splat('z');
    _ = pool.feed(1_000, &cid, 0, 0, &body, false);
    _ = pool.feed(1_100, &cid, 0, body.len, &body, false);
    const slot = pool.find(&cid, 0).?;

    try std.testing.expectEqual(@as(usize, reassembly.MIN_STREAM_BYTES), slot.covered);
    try std.testing.expectEqual(@as(u64, reassembly.MIN_STREAM_BYTES * 2), slot.reached);
    try std.testing.expectEqual(@as(u64, reassembly.MIN_STREAM_BYTES), slot.dropped);
}

test "zix http3 h3 reassembly: Pool, a request head takes an orphan fragment's slot" {
    var pool = try testPool(2);
    defer pool.deinit(std.testing.allocator);
    const cid = testCid(0xef);
    _ = pool.feed(1_000, &cid, 0, 64, "BODY", true);
    _ = pool.feed(1_000, &cid, 4, 64, "BODY", true);

    try std.testing.expect(pool.feed(1_100, &cid, 8, 0, "HEAD", false) == .waiting);
    try std.testing.expectEqualStrings("HEAD", pool.find(&cid, 8).?.assembled());
}

test "zix http3 h3 reassembly: Pool, a failed allocation frees what was opened" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{
        .fail_index = 3,
    });

    try std.testing.expectError(
        Error.ZixHttp3_Pool_OutOfMemory,
        init(failing.allocator(), 4, reassembly.DEFAULT_STREAM_BYTES),
    );
}

test "zix http3 h3 reassembly: Pool, heldBy counts the streams of one connection" {
    var pool = try init(std.testing.allocator, 4, 1024);
    defer pool.deinit(std.testing.allocator);
    const first = ConnId.fromSlice("client01");
    const second = ConnId.fromSlice("client02");

    _ = pool.feed(1, &first, 0, 0, "a", false);
    _ = pool.feed(1, &first, 4, 0, "b", false);
    _ = pool.feed(1, &second, 0, 0, "c", false);

    try std.testing.expectEqual(@as(u64, 2), pool.heldBy(&first));
    try std.testing.expectEqual(@as(u64, 1), pool.heldBy(&second));
}

