//! ZIX Webrtc table Table
//!
//! ### file: src/zix/udp/webrtc/table/Table.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The peers one worker holds.
//!
//! ### note:
//!
//! Usage:
//! ```zig
//! var table = try Table.init(allocator, config.max_peers);
//! defer table.deinit();
//!
//! const peer = try table.acquire(address, options, secrets, now_ms) orelse return;
//! _ = try peer.handle(datagram, now_ms);
//!
//! table.dropDead();
//! ```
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
const Slot = @import("Slot.zig");
const connection = @import("../connection.zig");
const table_mod = @import("../table.zig");

const IpAddress = std.Io.net.IpAddress;
const EcdsaP256 = std.crypto.sign.ecdsa.EcdsaP256Sha256;

// --------------------------------------------------------- //
// Fields:

allocator: std.mem.Allocator,
slots: []Slot,
/// How many slots are taken.
live: usize,

const Self = @This();

// --------------------------------------------------------- //
// Private:

fn allocError(err: std.mem.Allocator.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.OutOfMemory => Error.ZixWebrtc_Table_OutOfMemory,
    };
}

fn allocInitError(err: std.mem.Allocator.Error) InitError {
    @branchHint(.cold);

    return switch (err) {
        error.OutOfMemory => InitError.ZixWebrtc_Table_OutOfMemory,
    };
}

/// Map a Connection error onto the same condition of this module.
fn connectionInitError(err: connection.Connection.InitError) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_Connection_OutOfMemory => Error.ZixWebrtc_Table_OutOfMemory,
    };
}

/// The first free slot, or null when the table is full.
fn freeSlot(self: *Self) ?*Slot {
    for (self.slots) |*slot| {
        if (slot.peer == null) return slot;
    }

    return null;
}

// --------------------------------------------------------- //
// Public:

/// What `init` can raise.
pub const InitError = error{
    /// The allocator has no memory left.
    ZixWebrtc_Table_OutOfMemory,
};

pub const Error = InitError;

/// Walks the peers a table holds, skipping the free slots.
pub const Iterator = struct {
    table: *Self,
    index: usize,

    /// The next peer, or null at the end.
    pub fn next(self: *Iterator) ?*connection.Connection {
        while (self.index < self.table.slots.len) {
            const slot = &self.table.slots[self.index];
            self.index += 1;

            if (slot.peer) |peer| return peer;
        }

        return null;
    }
};

/// Build an empty table.
///
/// Param:
/// allocator - std.mem.Allocator (owns the slots and every connection in them)
/// max_peers - usize (how many peers this table holds at once, at least one)
///
/// Return:
/// - Table
/// - Error.ZixWebrtc_Table_OutOfMemory
pub fn init(allocator: std.mem.Allocator, max_peers: usize) InitError!Self {
    const slots = allocator.alloc(
        Slot,
        @max(max_peers, 1),
    ) catch |err| return allocInitError(err);

    for (slots) |*slot| slot.peer = null;

    return .{
        .allocator = allocator,
        .slots = slots,
        .live = 0,
    };
}

/// Free every connection still held, then the slots.
pub fn deinit(self: *Self) void {
    for (self.slots) |*slot| {
        const peer = slot.peer orelse continue;

        peer.deinit();
        self.allocator.destroy(peer);
        slot.peer = null;
    }

    self.allocator.free(self.slots);
    self.live = 0;
}

/// The connection for an address, or null when that address has none.
///
/// Param:
/// address - IpAddress
///
/// Return:
/// - ?*connection.Connection
pub fn find(self: *Self, address: IpAddress) ?*connection.Connection {
    for (self.slots) |*slot| {
        const peer = slot.peer orelse continue;

        if (slot.address.eql(&address)) return peer;
    }

    return null;
}

/// The connection for an address, building one when it is new.
///
/// Note:
/// - Answers null when the table is full, which reads to that peer as a check nobody replied
///   to. It retransmits, and gets in once a slot frees.
///
/// Param:
/// address - IpAddress
/// options - connection.Options
/// secrets - connection.Secrets (fresh per connection, only read when one is built)
/// now_ms - u64 (monotonic milliseconds)
///
/// Return:
/// - ?*connection.Connection
/// - Error.ZixWebrtc_Table_OutOfMemory
pub fn acquire(
    self: *Self,
    address: IpAddress,
    options: connection.Options,
    secrets: connection.Secrets,
    now_ms: u64,
) Error!?*connection.Connection {
    if (self.find(address)) |peer| return peer;

    const slot = self.freeSlot() orelse return null;

    const peer = self.allocator.create(connection.Connection) catch |err| return allocError(err);
    errdefer self.allocator.destroy(peer);

    peer.* = connection.Connection.init(
        self.allocator,
        address,
        options,
        secrets,
        now_ms,
    ) catch |err| return connectionInitError(err);

    slot.address = address;
    slot.peer = peer;
    self.live += 1;

    return peer;
}

/// Drop one peer, freeing its connection.
///
/// Param:
/// address - IpAddress
///
/// Return:
/// - true when a peer was there and is now gone
pub fn release(self: *Self, address: IpAddress) bool {
    for (self.slots) |*slot| {
        const peer = slot.peer orelse continue;

        if (!slot.address.eql(&address)) continue;

        peer.deinit();
        self.allocator.destroy(peer);
        slot.peer = null;
        self.live -= 1;

        return true;
    }

    return false;
}

/// Drop every connection that has said it is finished.
///
/// Return:
/// - usize (how many were dropped)
pub fn dropDead(self: *Self) usize {
    var dropped: usize = 0;

    for (self.slots) |*slot| {
        const peer = slot.peer orelse continue;

        if (!peer.isDead()) continue;

        peer.deinit();
        self.allocator.destroy(peer);
        slot.peer = null;
        self.live -= 1;
        dropped += 1;
    }

    return dropped;
}

/// The soonest deadline across every peer, or null when none has one.
///
/// Return:
/// - ?u64 (monotonic milliseconds)
pub fn earliestDeadline(self: *Self) ?u64 {
    var soonest: ?u64 = null;

    for (self.slots) |*slot| {
        const peer = slot.peer orelse continue;
        const at_ms = peer.deadline() orelse continue;

        if (soonest == null or at_ms < soonest.?) soonest = at_ms;
    }

    return soonest;
}

/// Walk every peer the table holds.
pub fn iterator(self: *Self) Iterator {
    return .{
        .table = self,
        .index = 0,
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const TEST_DER = [_]u8{ 0x30, 0x03, 0x01, 0x02, 0x03 };

fn testAddress(port: u16) IpAddress {
    return .{ .ip4 = .{
        .bytes = .{ 127, 0, 0, 1 },
        .port = port,
    } };
}

fn testOptions() !connection.Options {
    var secret: [32]u8 = undefined;
    _ = try std.fmt.hexToBytes(
        &secret,
        "0b76f7f1c7bf6e20029ddb566795e58da5ba63ffbdb914bf699bfbed3147d32c",
    );

    return .{
        .ice_ufrag = "zixL",
        .ice_password = "zixlocalpasswordaaaaaa",
        .peer_ice_ufrag = "peer",
        .certificate_der = &TEST_DER,
        .signing_key = try EcdsaP256.KeyPair.fromSecretKey(
            try EcdsaP256.SecretKey.fromBytes(secret),
        ),
    };
}

fn testSecrets() connection.Secrets {
    return .{
        .dtls_cookie = @splat(0x5A),
        .sctp_cookie = @splat(0x6B),
        .server_random = @splat(0x33),
        .server_eph_secret = @splat(0x44),
        .sctp_tag = 0x11223344,
        .sctp_initial_tsn = 1000,
    };
}

test "zix webrtc: table, an empty table finds nothing and holds nobody" {
    var table = try Self.init(std.testing.allocator, 4);
    defer table.deinit();

    try std.testing.expectEqual(@as(usize, 0), table.live);
    try std.testing.expect(table.find(testAddress(1000)) == null);
    try std.testing.expectEqual(@as(?u64, null), table.earliestDeadline());

    var walk = table.iterator();
    try std.testing.expect(walk.next() == null);
}

test "zix webrtc: table, acquiring the same address twice returns the same connection" {
    var table = try Self.init(std.testing.allocator, 4);
    defer table.deinit();

    const first = (try table.acquire(testAddress(1000), try testOptions(), testSecrets(), 0)).?;
    const again = (try table.acquire(
        testAddress(1000),
        try testOptions(),
        testSecrets(),
        500,
    )).?;

    try std.testing.expectEqual(first, again);
    try std.testing.expectEqual(@as(usize, 1), table.live);
}

test "zix webrtc: table, separate addresses get separate connections" {
    var table = try Self.init(std.testing.allocator, 4);
    defer table.deinit();

    const first = (try table.acquire(testAddress(1000), try testOptions(), testSecrets(), 0)).?;
    const second = (try table.acquire(testAddress(1001), try testOptions(), testSecrets(), 0)).?;

    try std.testing.expect(first != second);
    try std.testing.expectEqual(@as(usize, 2), table.live);
    try std.testing.expectEqual(first, table.find(testAddress(1000)).?);
    try std.testing.expectEqual(second, table.find(testAddress(1001)).?);
}

test "zix webrtc: table, a full table answers null rather than evicting" {
    var table = try Self.init(std.testing.allocator, 2);
    defer table.deinit();

    _ = (try table.acquire(testAddress(1000), try testOptions(), testSecrets(), 0)).?;
    _ = (try table.acquire(testAddress(1001), try testOptions(), testSecrets(), 0)).?;

    try std.testing.expect(
        (try table.acquire(testAddress(1002), try testOptions(), testSecrets(), 0)) == null,
    );

    // The two already in are untouched.
    try std.testing.expectEqual(@as(usize, 2), table.live);
    try std.testing.expect(table.find(testAddress(1000)) != null);
    try std.testing.expect(table.find(testAddress(1001)) != null);
}

test "zix webrtc: table, releasing frees the slot for the next peer" {
    var table = try Self.init(std.testing.allocator, 1);
    defer table.deinit();

    _ = (try table.acquire(testAddress(1000), try testOptions(), testSecrets(), 0)).?;
    try std.testing.expect(
        (try table.acquire(testAddress(1001), try testOptions(), testSecrets(), 0)) == null,
    );

    try std.testing.expect(table.release(testAddress(1000)));
    try std.testing.expectEqual(@as(usize, 0), table.live);
    try std.testing.expect(!table.release(testAddress(1000)));

    try std.testing.expect(
        (try table.acquire(testAddress(1001), try testOptions(), testSecrets(), 0)) != null,
    );
}

test "zix webrtc: table, dropDead takes only the connections that finished" {
    var table = try Self.init(std.testing.allocator, 4);
    defer table.deinit();

    const alive = (try table.acquire(testAddress(1000), try testOptions(), testSecrets(), 0)).?;
    const doomed = (try table.acquire(testAddress(1001), try testOptions(), testSecrets(), 0)).?;

    // Its idle deadline passes, which is what ends a peer that stopped speaking.
    _ = doomed.tick(30_000);

    try std.testing.expectEqual(@as(usize, 1), table.dropDead());
    try std.testing.expectEqual(@as(usize, 1), table.live);
    try std.testing.expectEqual(alive, table.find(testAddress(1000)).?);
    try std.testing.expect(table.find(testAddress(1001)) == null);
}

test "zix webrtc: table, the earliest deadline is the soonest across every peer" {
    var table = try Self.init(std.testing.allocator, 4);
    defer table.deinit();

    _ = (try table.acquire(testAddress(1000), try testOptions(), testSecrets(), 5_000)).?;
    _ = (try table.acquire(testAddress(1001), try testOptions(), testSecrets(), 1_000)).?;

    // Both are counting down their idle window, so the older peer expires first.
    try std.testing.expectEqual(@as(?u64, 31_000), table.earliestDeadline());
}

test "zix webrtc: table, the iterator walks every peer and skips the gaps" {
    var table = try Self.init(std.testing.allocator, 4);
    defer table.deinit();

    _ = (try table.acquire(testAddress(1000), try testOptions(), testSecrets(), 0)).?;
    _ = (try table.acquire(testAddress(1001), try testOptions(), testSecrets(), 0)).?;
    _ = (try table.acquire(testAddress(1002), try testOptions(), testSecrets(), 0)).?;
    _ = table.release(testAddress(1001));

    var seen: usize = 0;
    var walk = table.iterator();
    while (walk.next()) |_| seen += 1;

    try std.testing.expectEqual(@as(usize, 2), seen);
}

test "zix webrtc: table, a zero ceiling still holds one peer rather than none" {
    var table = try Self.init(std.testing.allocator, 0);
    defer table.deinit();

    try std.testing.expect(
        (try table.acquire(testAddress(1000), try testOptions(), testSecrets(), 0)) != null,
    );
    try std.testing.expect(
        (try table.acquire(testAddress(1001), try testOptions(), testSecrets(), 0)) == null,
    );
}

