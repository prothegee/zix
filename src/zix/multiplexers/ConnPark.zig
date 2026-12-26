//! ZIX Multiplexers ConnPark
//!
//! ### file: src/zix/multiplexers/ConnPark.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Holds idle sockets for a group of worker threads and hands back one that
//! became readable.
//!
//! ### note:
//!
//! epoll on Linux, kqueue on macOS and the BSDs. Any thread may call any
//! function. Interest is one-shot: a socket is reported to one worker, then stays
//! quiet until that worker calls rearm. Closing a socket removes it.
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
const builtin = @import("builtin");
const linux = std.os.linux;

// --------------------------------------------------------- //
// Fields:

/// The epoll or kqueue descriptor.
queue_fd: std.posix.fd_t,

const Self = @This();

// --------------------------------------------------------- //
// Private:

const Backend = enum { EPOLL, KQUEUE, NONE };

const BACKEND: Backend = switch (builtin.target.os.tag) {
    .linux => .EPOLL,
    .macos,
    .ios,
    .tvos,
    .watchos,
    .visionos,
    .freebsd,
    .netbsd,
    .openbsd,
    .dragonfly,
    => .KQUEUE,
    else => .NONE,
};

/// Wake on incoming bytes or a peer hangup.
const EPOLL_READABLE: u32 = linux.EPOLL.IN | linux.EPOLL.RDHUP;

/// Wake on room to write alone. A peer that half closed would keep waking it.
const EPOLL_WRITABLE: u32 = linux.EPOLL.OUT;

fn epollArm(
    self: *const Self,
    op: u32,
    fd: std.posix.fd_t,
    interest: u32,
    token: usize,
) Error!void {
    var event: linux.epoll_event = .{
        .events = interest | linux.EPOLL.ONESHOT,
        .data = .{ .u64 = token },
    };
    const rc = linux.epoll_ctl(self.queue_fd, op, fd, &event);

    if (linux.errno(rc) != .SUCCESS) return Error.ZixMultiplexers_ConnPark_WatchFailed;
}

fn epollWait(self: *const Self, timeout_ms: u31) Error!?usize {
    var events: [1]linux.epoll_event = undefined;
    const rc = linux.epoll_wait(self.queue_fd, &events, events.len, timeout_ms);

    return switch (linux.errno(rc)) {
        .SUCCESS => if (rc == 0) null else @intCast(events[0].data.u64),
        .INTR => null,
        else => Error.ZixMultiplexers_ConnPark_WaitFailed,
    };
}

fn kqueueArm(
    self: *const Self,
    fd: std.posix.fd_t,
    filter: @FieldType(std.c.Kevent, "filter"),
    token: usize,
) Error!void {
    var change = std.mem.zeroes(std.c.Kevent);
    change.ident = @intCast(fd);
    change.filter = filter;
    change.flags = std.c.EV.ADD | std.c.EV.ONESHOT;
    change.udata = token;

    var changes = [1]std.c.Kevent{change};
    var none: [1]std.c.Kevent = undefined;
    const rc = std.c.kevent(self.queue_fd, &changes, changes.len, &none, 0, null);

    if (std.c.errno(rc) != .SUCCESS) return Error.ZixMultiplexers_ConnPark_WatchFailed;
}

fn kqueueWait(self: *const Self, timeout_ms: u31) Error!?usize {
    const timeout: std.c.timespec = .{
        .sec = @intCast(timeout_ms / 1000),
        .nsec = @intCast(@as(u64, timeout_ms % 1000) * std.time.ns_per_ms),
    };
    var none: [1]std.c.Kevent = undefined;
    var events: [1]std.c.Kevent = undefined;
    const rc = std.c.kevent(self.queue_fd, &none, 0, &events, events.len, &timeout);

    return switch (std.c.errno(rc)) {
        .SUCCESS => if (rc == 0) null else events[0].udata,
        .INTR => null,
        else => Error.ZixMultiplexers_ConnPark_WaitFailed,
    };
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The target has neither epoll nor kqueue
    ZixMultiplexers_ConnPark_Unsupported,
    /// The epoll or kqueue descriptor could not be created
    ZixMultiplexers_ConnPark_CreateFailed,
    /// The kernel refused to watch the socket
    ZixMultiplexers_ConnPark_WatchFailed,
    /// Waiting on the epoll or kqueue descriptor failed
    ZixMultiplexers_ConnPark_WaitFailed,
};

/// Create an empty park.
///
/// Return:
/// - Self
/// - Error.ZixMultiplexers_ConnPark_Unsupported without epoll or kqueue
/// - Error.ZixMultiplexers_ConnPark_CreateFailed when the kernel refuses
pub fn init() Error!Self {
    switch (comptime BACKEND) {
        .EPOLL => {
            const rc = linux.epoll_create1(linux.EPOLL.CLOEXEC);
            if (linux.errno(rc) != .SUCCESS) return Error.ZixMultiplexers_ConnPark_CreateFailed;

            return .{
                .queue_fd = @intCast(rc),
            };
        },
        .KQUEUE => {
            const rc = std.c.kqueue();
            if (std.c.errno(rc) != .SUCCESS) return Error.ZixMultiplexers_ConnPark_CreateFailed;

            return .{
                .queue_fd = rc,
            };
        },
        .NONE => return Error.ZixMultiplexers_ConnPark_Unsupported,
    }
}

/// Release the park. The sockets in it stay open.
pub fn deinit(self: *Self) void {
    if (comptime BACKEND == .NONE) return;

    _ = std.posix.system.close(self.queue_fd);
}

/// Park a new socket until it is readable once.
///
/// Note:
/// - Another thread may own the socket before this call returns.
///
/// Param:
/// fd - std.posix.fd_t (the socket, not in the park yet)
/// token - usize (what wait returns for this socket)
///
/// Return:
/// - void
/// - Error.ZixMultiplexers_ConnPark_WatchFailed, the caller keeps the socket
pub fn watch(self: *const Self, fd: std.posix.fd_t, token: usize) Error!void {
    return switch (comptime BACKEND) {
        .EPOLL => self.epollArm(linux.EPOLL.CTL_ADD, fd, EPOLL_READABLE, token),
        .KQUEUE => self.kqueueArm(fd, std.c.EVFILT.READ, token),
        .NONE => Error.ZixMultiplexers_ConnPark_Unsupported,
    };
}

/// Park a socket again after wait reported it.
///
/// Note:
/// - Another thread may own the socket before this call returns.
///
/// Param:
/// fd - std.posix.fd_t (a socket that went through watch)
/// token - usize (what wait returns for this socket)
///
/// Return:
/// - void
/// - Error.ZixMultiplexers_ConnPark_WatchFailed, the caller keeps the socket
pub fn rearm(self: *const Self, fd: std.posix.fd_t, token: usize) Error!void {
    return switch (comptime BACKEND) {
        .EPOLL => self.epollArm(linux.EPOLL.CTL_MOD, fd, EPOLL_READABLE, token),
        .KQUEUE => self.kqueueArm(fd, std.c.EVFILT.READ, token),
        .NONE => Error.ZixMultiplexers_ConnPark_Unsupported,
    };
}

/// Park a socket after wait reported it, until it takes bytes again.
///
/// Note:
/// - Incoming bytes do not wake it. A peer that is gone does.
/// - Another thread may own the socket before this call returns.
///
/// Param:
/// fd - std.posix.fd_t (a socket that went through watch)
/// token - usize (what wait returns for this socket)
///
/// Return:
/// - void
/// - Error.ZixMultiplexers_ConnPark_WatchFailed, the caller keeps the socket
pub fn rearmWritable(self: *const Self, fd: std.posix.fd_t, token: usize) Error!void {
    return switch (comptime BACKEND) {
        .EPOLL => self.epollArm(linux.EPOLL.CTL_MOD, fd, EPOLL_WRITABLE, token),
        .KQUEUE => self.kqueueArm(fd, std.c.EVFILT.WRITE, token),
        .NONE => Error.ZixMultiplexers_ConnPark_Unsupported,
    };
}

/// Wait for one ready socket. A peer hangup counts as readable.
///
/// Param:
/// timeout_ms - u31 (0 checks once and returns at once)
///
/// Return:
/// - usize (the token of the socket, owned by the caller until rearm)
/// - null when the timeout elapsed or a signal arrived
/// - Error.ZixMultiplexers_ConnPark_WaitFailed when the wait fails
pub fn wait(self: *const Self, timeout_ms: u31) Error!?usize {
    return switch (comptime BACKEND) {
        .EPOLL => self.epollWait(timeout_ms),
        .KQUEUE => self.kqueueWait(timeout_ms),
        .NONE => Error.ZixMultiplexers_ConnPark_Unsupported,
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const pair = @import("../utils/socket/pair.zig");

fn testClose(fd: std.posix.fd_t) void {
    _ = std.posix.system.close(fd);
}

fn testSend(fd: std.posix.fd_t) !void {
    const rc = std.posix.system.write(fd, "x", 1);
    if (std.posix.errno(rc) != .SUCCESS) return error.TestWriteFailed;
}

test "zix multiplexers: ConnPark, wait on an empty park is null" {
    if (comptime BACKEND == .NONE) return error.SkipZigTest;

    var park = try Self.init();
    defer park.deinit();

    try std.testing.expectEqual(@as(?usize, null), try park.wait(0));
}

test "zix multiplexers: ConnPark, wait on an idle socket is null" {
    if (comptime BACKEND == .NONE) return error.SkipZigTest;

    var park = try Self.init();
    defer park.deinit();

    var fds: [2]std.posix.fd_t = undefined;
    try pair.open(std.testing.io, &fds);
    defer for (fds) |fd| testClose(fd);

    try park.watch(fds[0], 7);

    try std.testing.expectEqual(@as(?usize, null), try park.wait(10));
}

test "zix multiplexers: ConnPark, wait returns the token of a readable socket" {
    if (comptime BACKEND == .NONE) return error.SkipZigTest;

    var park = try Self.init();
    defer park.deinit();

    var fds: [2]std.posix.fd_t = undefined;
    try pair.open(std.testing.io, &fds);
    defer for (fds) |fd| testClose(fd);

    try park.watch(fds[0], std.math.maxInt(usize));
    try testSend(fds[1]);

    try std.testing.expectEqual(@as(?usize, std.math.maxInt(usize)), try park.wait(1000));
}

test "zix multiplexers: ConnPark, a reported socket stays quiet until rearm" {
    if (comptime BACKEND == .NONE) return error.SkipZigTest;

    var park = try Self.init();
    defer park.deinit();

    var fds: [2]std.posix.fd_t = undefined;
    try pair.open(std.testing.io, &fds);
    defer for (fds) |fd| testClose(fd);

    try park.watch(fds[0], 7);
    try testSend(fds[1]);
    _ = try park.wait(1000);

    try std.testing.expectEqual(@as(?usize, null), try park.wait(10));

    try park.rearm(fds[0], 8);

    try std.testing.expectEqual(@as(?usize, 8), try park.wait(1000));
}

test "zix multiplexers: ConnPark, a peer hangup is readable" {
    if (comptime BACKEND == .NONE) return error.SkipZigTest;

    var park = try Self.init();
    defer park.deinit();

    var fds: [2]std.posix.fd_t = undefined;
    try pair.open(std.testing.io, &fds);
    defer testClose(fds[0]);

    try park.watch(fds[0], 7);
    testClose(fds[1]);

    try std.testing.expectEqual(@as(?usize, 7), try park.wait(1000));
}

test "zix multiplexers: ConnPark, a closed socket leaves the park" {
    if (comptime BACKEND == .NONE) return error.SkipZigTest;

    var park = try Self.init();
    defer park.deinit();

    var fds: [2]std.posix.fd_t = undefined;
    try pair.open(std.testing.io, &fds);
    defer testClose(fds[1]);

    try park.watch(fds[0], 7);
    try testSend(fds[1]);
    testClose(fds[0]);

    try std.testing.expectEqual(@as(?usize, null), try park.wait(10));
}

test "zix multiplexers: ConnPark, watch on a bad descriptor is WatchFailed" {
    if (comptime BACKEND == .NONE) return error.SkipZigTest;

    var park = try Self.init();
    defer park.deinit();

    try std.testing.expectError(
        Error.ZixMultiplexers_ConnPark_WatchFailed,
        park.watch(std.math.maxInt(i32), 7),
    );
}

test "zix multiplexers: ConnPark, rearmWritable wakes on room to write" {
    if (comptime BACKEND == .NONE) return error.SkipZigTest;

    var park = try Self.init();
    defer park.deinit();

    var fds: [2]std.posix.fd_t = undefined;
    try pair.open(std.testing.io, &fds);
    defer for (fds) |fd| testClose(fd);

    try park.watch(fds[0], 7);
    try testSend(fds[1]);
    _ = try park.wait(1000);
    try park.rearmWritable(fds[0], 9);

    try std.testing.expectEqual(@as(?usize, 9), try park.wait(1000));
}

test "zix multiplexers: ConnPark, rearmWritable ignores incoming bytes on a full socket" {
    if (comptime BACKEND != .EPOLL) return error.SkipZigTest;

    var park = try Self.init();
    defer park.deinit();

    var fds: [2]std.posix.fd_t = undefined;
    try pair.open(std.testing.io, &fds);
    defer for (fds) |fd| testClose(fd);

    try park.watch(fds[0], 7);
    try testSend(fds[1]);
    _ = try park.wait(1000);

    // Fill the socket until the kernel takes no more.
    const block: [4096]u8 = @splat(0);
    while (linux.errno(linux.sendto(
        fds[0],
        &block,
        block.len,
        linux.MSG.DONTWAIT,
        null,
        0,
    )) == .SUCCESS) {}

    try park.rearmWritable(fds[0], 9);

    try std.testing.expectEqual(@as(?usize, null), try park.wait(10));
}

