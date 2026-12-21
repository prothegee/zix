//! ZIX Http1 ConnRegistry
//!
//! ### file: src/zix/tcp/http1/ConnRegistry.zig
//! 
//! ### author: Prana Ron
//! 
//! ---------------------------------------------------------
//! 
//! ### brief:
//! 
//! Registry of live connections, for the server stop and the timeout sweep.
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
/// Entries in the list, readable without the mutex.
count: std.atomic.Value(usize) = .init(0),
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
    _ = self.count.fetchSub(1, .monotonic);
}

// Deadline helpers. Adjust the .raw shape if std.Io.Clock.Timestamp
// changes in a future Zig version.
fn pastDeadline(io: std.Io) std.Io.Clock.Timestamp {
    // "now" is already at or before the "now" that evict reads, so
    // the compare(.gte) inside evict will always be true.
    return std.Io.Clock.Timestamp.now(io, .real);
}

fn futureDeadline() std.Io.Clock.Timestamp {
    // maxInt keeps this far beyond any test runtime, so evict will
    // never trigger.
    return .{
        .raw = .{ .nanoseconds = std.math.maxInt(i96) },
        .clock = .real,
    };
}

fn makeEntry(fd: std.posix.socket_t, deadline: std.Io.Clock.Timestamp) ConnEntry {
    // Adjust if ConnEntry requires additional fields.
    return .{
        .fd = fd,
        .deadline = deadline,
        .done = .init(false),
    };
}

// --------------------------------------------------------- //
// Public:

/// ZIX Http1 connection registry error
pub const Error = error {
    /// shutdownAll already ran, the caller closes the connection
    ZixHttp1_ConnRegistry_Closed,
    ZixHttp1_ConnRegistry_ShutdownFailed,
};

pub fn register(self: *Self, entry: *ConnEntry, io: std.Io) Error!void {
    self.mutex.lockUncancelable(io);
    defer self.mutex.unlock(io);

    if (self.closed) return Error.ZixHttp1_ConnRegistry_Closed;

    entry.prev = self.last;
    entry.next = null;
    entry.linked = true;

    if (self.last) |last| last.next = entry else self.first = entry;
    self.last = entry;
    _ = self.count.fetchAdd(1, .monotonic);
}

pub fn deregister(self: *Self, entry: *ConnEntry, io: std.Io) void {
    entry.done.store(true, .release);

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

/// Shut down every registered connection and refuse new ones. A blocked read
/// then sees EOF.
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

/// Shut down every registered connection past its deadline. The blocked
/// serve loop then sees EOF and tears the connection down normally.
pub fn evict(self: *Self, io: std.Io) Error!void {
    self.mutex.lockUncancelable(io);
    defer self.mutex.unlock(io);

    var shutdown_failed = false;
    const now = std.Io.Clock.Timestamp.now(io, .real);
    var cursor = self.first;
    while (cursor) |entry| : (cursor = entry.next) {
        if (entry.done.load(.acquire) or !now.compare(.gte, entry.deadline)) continue;

        const rc = std.posix.system.shutdown(entry.fd, std.posix.SHUT.RDWR);
        switch (std.posix.errno(rc)) {
            .SUCCESS => {},
            else => shutdown_failed = true,
        }
    }

    if (shutdown_failed) return Error.ZixHttp1_ConnRegistry_ShutdownFailed;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const pair = @import("../../utils/socket/pair.zig");

/// Entries in the registry, in order.
fn testExpectEntries(registry: *const Self, expected: []const *ConnEntry) !void {
    try std.testing.expectEqual(expected.len, registry.count.load(.monotonic));

    var cursor = registry.first;
    for (expected) |entry| {
        try std.testing.expectEqual(entry, cursor.?);
        cursor = entry.next;
    }

    try std.testing.expectEqual(@as(?*ConnEntry, null), cursor);
    if (expected.len == 0) try std.testing.expectEqual(@as(?*ConnEntry, null), registry.last);
}

test "zix http1: ConnRegistry, register appends entry" {
    const io = std.testing.io;
    var registry: Self = .{};

    var entry = makeEntry(0, pastDeadline(io));

    try registry.register(&entry, io);

    try testExpectEntries(&registry, &.{&entry});
}

test "zix http1: ConnRegistry, register preserves insertion order" {
    const io = std.testing.io;
    var registry: Self = .{};

    var entry_a = makeEntry(0, pastDeadline(io));
    var entry_b = makeEntry(0, pastDeadline(io));
    var entry_c = makeEntry(0, pastDeadline(io));

    try registry.register(&entry_a, io);
    try registry.register(&entry_b, io);
    try registry.register(&entry_c, io);

    try testExpectEntries(&registry, &.{ &entry_a, &entry_b, &entry_c });
}

test "zix http1: ConnRegistry, deregister completes the entry" {
    const io = std.testing.io;
    var registry: Self = .{};

    var entry = makeEntry(0, pastDeadline(io));
    try registry.register(&entry, io);

    registry.deregister(&entry, io);

    try std.testing.expect(entry.done.load(.acquire));
    try testExpectEntries(&registry, &.{});
}

test "zix http1: ConnRegistry, deregister leaves other entries intact" {
    const io = std.testing.io;
    var registry: Self = .{};

    var entry_a = makeEntry(0, pastDeadline(io));
    var entry_b = makeEntry(0, pastDeadline(io));
    try registry.register(&entry_a, io);
    try registry.register(&entry_b, io);

    registry.deregister(&entry_a, io);

    try std.testing.expect(entry_a.done.load(.acquire));
    try std.testing.expect(!entry_b.done.load(.acquire));
    try testExpectEntries(&registry, &.{&entry_b});
}

test "zix http1: ConnRegistry, deregister ignores an unknown entry" {
    const io = std.testing.io;
    var registry: Self = .{};

    var entry = makeEntry(0, pastDeadline(io));
    var other = makeEntry(0, pastDeadline(io));
    try registry.register(&entry, io);

    registry.deregister(&other, io);

    try std.testing.expect(!entry.done.load(.acquire));
    try testExpectEntries(&registry, &.{&entry});
}

test "zix http1: ConnRegistry, evict shuts down a past-deadline entry" {
    const io = std.testing.io;
    var registry: Self = .{};

    var fds: [2]std.posix.fd_t = undefined;
    try pair.open(io, &fds);
    defer _ = std.posix.system.close(fds[1]);
    defer _ = std.posix.system.close(fds[0]);

    var entry = makeEntry(fds[0], pastDeadline(io));
    try registry.register(&entry, io);

    try registry.evict(io);

    // The peer sees EOF after the local end is shut down.
    var buf: [1]u8 = undefined;
    const bytes_read = try std.posix.read(fds[1], &buf);

    try std.testing.expectEqual(0, bytes_read);
}

test "zix http1: ConnRegistry, evict skips a done entry" {
    const io = std.testing.io;
    var registry: Self = .{};

    var fds: [2]std.posix.fd_t = undefined;
    try pair.open(io, &fds);
    defer _ = std.posix.system.close(fds[1]);
    defer _ = std.posix.system.close(fds[0]);

    var entry = makeEntry(fds[0], pastDeadline(io));
    entry.done.store(true, .release);
    try registry.register(&entry, io);

    try registry.evict(io);

    // No shutdown happened, so the peer stays idle (poll times out).
    var poll_fds = [_]std.posix.pollfd{
        .{ .fd = fds[1], .events = std.posix.POLL.IN, .revents = 0 },
    };
    const ready = try std.posix.poll(&poll_fds, 10);

    try std.testing.expectEqual(0, ready);
}

test "zix http1: ConnRegistry, evict skips a future-deadline entry" {
    const io = std.testing.io;
    var registry: Self = .{};

    var fds: [2]std.posix.fd_t = undefined;
    try pair.open(io, &fds);
    defer _ = std.posix.system.close(fds[1]);
    defer _ = std.posix.system.close(fds[0]);

    var entry = makeEntry(fds[0], futureDeadline());
    try registry.register(&entry, io);

    try registry.evict(io);

    // Deadline not reached, so shutdown was not called.
    var poll_fds = [_]std.posix.pollfd{
        .{ .fd = fds[1], .events = std.posix.POLL.IN, .revents = 0 },
    };
    const ready = try std.posix.poll(&poll_fds, 10);

    try std.testing.expectEqual(0, ready);
}

test "zix http1: ConnRegistry, deregister from the middle keeps the order" {
    const io = std.testing.io;
    var registry: Self = .{};

    var entry_a = makeEntry(0, pastDeadline(io));
    var entry_b = makeEntry(0, pastDeadline(io));
    var entry_c = makeEntry(0, pastDeadline(io));
    try registry.register(&entry_a, io);
    try registry.register(&entry_b, io);
    try registry.register(&entry_c, io);

    registry.deregister(&entry_b, io);

    try testExpectEntries(&registry, &.{ &entry_a, &entry_c });
}

test "zix http1: ConnRegistry, deregister twice is safe" {
    const io = std.testing.io;
    var registry: Self = .{};

    var entry_a = makeEntry(0, pastDeadline(io));
    var entry_b = makeEntry(0, pastDeadline(io));
    try registry.register(&entry_a, io);
    try registry.register(&entry_b, io);

    registry.deregister(&entry_b, io);
    registry.deregister(&entry_b, io);

    try testExpectEntries(&registry, &.{&entry_a});
}

test "zix http1: ConnRegistry, pop returns the oldest entry" {
    const io = std.testing.io;
    var registry: Self = .{};

    var entry_a = makeEntry(0, pastDeadline(io));
    var entry_b = makeEntry(0, pastDeadline(io));
    try registry.register(&entry_a, io);
    try registry.register(&entry_b, io);

    try std.testing.expectEqual(@as(?*ConnEntry, &entry_a), registry.pop(io));
    try testExpectEntries(&registry, &.{&entry_b});
}

test "zix http1: ConnRegistry, pop on an empty registry is null" {
    var registry: Self = .{};

    try std.testing.expectEqual(@as(?*ConnEntry, null), registry.pop(std.testing.io));
}

test "zix http1: ConnRegistry, shutdownAll ends a connection before its deadline" {
    const io = std.testing.io;
    var registry: Self = .{};

    var fds: [2]std.posix.fd_t = undefined;
    try pair.open(io, &fds);
    defer _ = std.posix.system.close(fds[1]);
    defer _ = std.posix.system.close(fds[0]);

    var entry = makeEntry(fds[0], futureDeadline());
    try registry.register(&entry, io);

    registry.shutdownAll(io);

    var buf: [1]u8 = undefined;
    try std.testing.expectEqual(0, try std.posix.read(fds[1], &buf));
}

test "zix http1: ConnRegistry, register after shutdownAll is Closed" {
    const io = std.testing.io;
    var registry: Self = .{};
    registry.shutdownAll(io);

    var entry = makeEntry(0, pastDeadline(io));

    try std.testing.expectError(
        Error.ZixHttp1_ConnRegistry_Closed,
        registry.register(&entry, io),
    );
    try testExpectEntries(&registry, &.{});
}

