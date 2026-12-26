//! ZIX Http2 Grpc ConnRegistry
//!
//! ### file: src/zix/tcp/http2/grpc/ConnRegistry.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Registry of live gRPC .ASYNC connections, so the server stop can shut every one
//! of them down.
//!
//! ### note:
//!
//! A linked list through the entries: register and deregister cost the same for
//! one connection or many, and neither allocates. The caller owns each entry.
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
const ConnEntry = @import("ConnEntry.zig");

// --------------------------------------------------------- //
// Fields:

mutex: std.Io.Mutex = .init,
first: ?*ConnEntry = null,
last: ?*ConnEntry = null,
/// Set by shutdownAll. A closed registry takes no new entry.
closed: bool = false,

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// Take entry out of the list. The caller holds the mutex.
fn unlink(self: *Self, entry: *ConnEntry) void {
    if (entry.prev) |prev| prev.next = entry.next else self.first = entry.next;
    if (entry.next) |next| next.prev = entry.prev else self.last = entry.prev;

    entry.prev = null;
    entry.next = null;
    entry.linked = false;
}

// --------------------------------------------------------- //
// Public:

/// ZIX Http2 Grpc connection registry error
pub const Error = error {
    /// shutdownAll already ran, the caller closes the connection
    ZixHttp2_GrpcConnRegistry_Closed,
};

/// Add entry at the end of the list.
///
/// Return:
/// - void
/// - Error.ZixHttp2_GrpcConnRegistry_Closed after shutdownAll, the entry stays out
pub fn register(self: *Self, entry: *ConnEntry, io: std.Io) Error!void {
    self.mutex.lockUncancelable(io);
    defer self.mutex.unlock(io);

    if (self.closed) return Error.ZixHttp2_GrpcConnRegistry_Closed;

    entry.prev = self.last;
    entry.next = null;
    entry.linked = true;

    if (self.last) |last| last.next = entry else self.first = entry;
    self.last = entry;
}

/// Take entry out of the list. An entry not in the list is left alone.
pub fn deregister(self: *Self, entry: *ConnEntry, io: std.Io) void {
    self.mutex.lockUncancelable(io);
    defer self.mutex.unlock(io);

    if (entry.linked) self.unlink(entry);
}

/// Take the oldest entry out of the registry.
///
/// Return:
/// - *ConnEntry (now owned by the caller alone)
/// - null when the registry is empty
pub fn pop(self: *Self, io: std.Io) ?*ConnEntry {
    self.mutex.lockUncancelable(io);
    defer self.mutex.unlock(io);

    const entry = self.first orelse return null;
    self.unlink(entry);

    return entry;
}

/// Shut down every registered connection and refuse new ones. A worker in the
/// middle of a connection then sees EOF or a failed write.
pub fn shutdownAll(self: *Self, io: std.Io) void {
    self.mutex.lockUncancelable(io);
    defer self.mutex.unlock(io);

    self.closed = true;

    var cursor = self.first;
    while (cursor) |entry| : (cursor = entry.next) {
        // Best effort: a socket the peer already reset reports NOTCONN.
        _ = std.posix.system.shutdown(entry.fd, std.posix.SHUT.RDWR);
    }
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const builtin = @import("builtin");
const pair = @import("../../../utils/socket/pair.zig");

fn makeEntry(fd: std.posix.fd_t) ConnEntry {
    return .{
        .fd = fd,
        .conn = undefined,
    };
}

fn isLinux() bool {
    if (comptime builtin.target.os.tag == .linux) return true;

    std.log.info("this test drives a Linux socket pair, test skipped", .{});

    return false;
}

/// Entries in the registry, in order.
fn testExpectEntries(registry: *const Self, expected: []const *ConnEntry) !void {
    var cursor = registry.first;
    for (expected) |entry| {
        try std.testing.expectEqual(entry, cursor.?);
        cursor = entry.next;
    }

    try std.testing.expectEqual(@as(?*ConnEntry, null), cursor);
    if (expected.len == 0) try std.testing.expectEqual(@as(?*ConnEntry, null), registry.last);
}

test "zix http2 grpc: ConnRegistry, register appends entry" {
    var registry: Self = .{};
    var entry = makeEntry(0);

    try registry.register(&entry, std.testing.io);

    try std.testing.expect(entry.linked);
    try testExpectEntries(&registry, &.{&entry});
}

test "zix http2 grpc: ConnRegistry, register preserves insertion order" {
    const io = std.testing.io;
    var registry: Self = .{};

    var entry_a = makeEntry(0);
    var entry_b = makeEntry(0);
    var entry_c = makeEntry(0);

    try registry.register(&entry_a, io);
    try registry.register(&entry_b, io);
    try registry.register(&entry_c, io);

    try testExpectEntries(&registry, &.{ &entry_a, &entry_b, &entry_c });
}

test "zix http2 grpc: ConnRegistry, deregister leaves other entries intact" {
    const io = std.testing.io;
    var registry: Self = .{};

    var entry_a = makeEntry(0);
    var entry_b = makeEntry(0);
    try registry.register(&entry_a, io);
    try registry.register(&entry_b, io);

    registry.deregister(&entry_a, io);

    try std.testing.expect(!entry_a.linked);
    try testExpectEntries(&registry, &.{&entry_b});
}

test "zix http2 grpc: ConnRegistry, deregister from the middle keeps the order" {
    const io = std.testing.io;
    var registry: Self = .{};

    var entry_a = makeEntry(0);
    var entry_b = makeEntry(0);
    var entry_c = makeEntry(0);
    try registry.register(&entry_a, io);
    try registry.register(&entry_b, io);
    try registry.register(&entry_c, io);

    registry.deregister(&entry_b, io);

    try testExpectEntries(&registry, &.{ &entry_a, &entry_c });
}

test "zix http2 grpc: ConnRegistry, deregister ignores an unknown entry" {
    const io = std.testing.io;
    var registry: Self = .{};

    var entry = makeEntry(0);
    var other = makeEntry(0);
    try registry.register(&entry, io);

    registry.deregister(&other, io);

    try testExpectEntries(&registry, &.{&entry});
}

test "zix http2 grpc: ConnRegistry, deregister twice is safe" {
    const io = std.testing.io;
    var registry: Self = .{};

    var entry_a = makeEntry(0);
    var entry_b = makeEntry(0);
    try registry.register(&entry_a, io);
    try registry.register(&entry_b, io);

    registry.deregister(&entry_b, io);
    registry.deregister(&entry_b, io);

    try testExpectEntries(&registry, &.{&entry_a});
}

test "zix http2 grpc: ConnRegistry, pop returns the oldest entry" {
    const io = std.testing.io;
    var registry: Self = .{};

    var entry_a = makeEntry(0);
    var entry_b = makeEntry(0);
    try registry.register(&entry_a, io);
    try registry.register(&entry_b, io);

    try std.testing.expectEqual(@as(?*ConnEntry, &entry_a), registry.pop(io));
    try std.testing.expect(!entry_a.linked);
    try testExpectEntries(&registry, &.{&entry_b});
}

test "zix http2 grpc: ConnRegistry, pop on an empty registry is null" {
    var registry: Self = .{};

    try std.testing.expectEqual(@as(?*ConnEntry, null), registry.pop(std.testing.io));
}

test "zix http2 grpc: ConnRegistry, shutdownAll ends a registered connection" {
    if (!isLinux()) return;

    const io = std.testing.io;
    var registry: Self = .{};

    var fds: [2]std.posix.fd_t = undefined;
    try pair.open(io, &fds);
    defer _ = std.posix.system.close(fds[1]);
    defer _ = std.posix.system.close(fds[0]);

    var entry = makeEntry(fds[0]);
    try registry.register(&entry, io);

    registry.shutdownAll(io);

    // The peer sees EOF after the local end is shut down.
    var buf: [1]u8 = undefined;

    try std.testing.expectEqual(0, try std.posix.read(fds[1], &buf));
}

test "zix http2 grpc: ConnRegistry, register after shutdownAll is Closed" {
    const io = std.testing.io;
    var registry: Self = .{};
    var entry = makeEntry(0);

    registry.shutdownAll(io);

    try std.testing.expectError(
        Error.ZixHttp2_GrpcConnRegistry_Closed,
        registry.register(&entry, io),
    );
    try std.testing.expect(!entry.linked);
}

test "zix http2 grpc: ConnRegistry, shutdownAll on an empty registry closes it" {
    var registry: Self = .{};

    registry.shutdownAll(std.testing.io);

    try std.testing.expect(registry.closed);
}

