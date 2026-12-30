//! ZIX Multiplexers AcceptPause
//!
//! ### file: src/zix/multiplexers/AcceptPause.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Keeps an event loop from spinning on a listener while the process is out of
//! descriptors or memory.
//!
//! ### note:
//!
//! A client that cannot be accepted stays in the kernel backlog, so a watched
//! listener reports ready again at once. The loop also serves connections, so it
//! must not sleep: only the listener is left alone for PAUSE_MS. One value belongs
//! to one listener of one worker. The epoll functions are Linux only.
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

/// When to accept again, in monotonic milliseconds. 0 means no pause is running.
resume_ms: u64 = 0,
/// Earliest time for the next log line, in monotonic milliseconds.
log_after_ms: u64 = 0,

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// Set what epfd reports for the listener. False when the kernel refused.
fn epollInterest(
    epfd: std.posix.fd_t,
    listener_fd: std.posix.fd_t,
    data: u64,
    events: u32,
) bool {
    var event = linux.epoll_event{
        .events = events,
        .data = .{ .u64 = data },
    };

    return linux.errno(
        linux.epoll_ctl(epfd, linux.EPOLL.CTL_MOD, listener_fd, &event),
    ) == .SUCCESS;
}

// --------------------------------------------------------- //
// Public:

/// How long the listener is left alone, in milliseconds.
pub const PAUSE_MS: u32 = 10;

/// PAUSE_MS as an io_uring timeout. Constant, so an armed entry may point at it.
pub const PAUSE_TIMESPEC: linux.kernel_timespec = .{
    .sec = 0,
    .nsec = PAUSE_MS * std.time.ns_per_ms,
};

/// At most one log line per listener in this time, in milliseconds.
pub const LOG_EVERY_MS: u64 = 1000;

/// Whether an accept failed for lack of descriptors or memory, so trying again
/// at once cannot work.
pub fn outOfResources(errno: linux.E) bool {
    return switch (errno) {
        .MFILE,
        .NFILE,
        .NOBUFS,
        .NOMEM,
        => true,
        else => false,
    };
}

/// Monotonic clock in milliseconds, 0 when it cannot be read.
pub fn nowMs() u64 {
    var spec: linux.timespec = undefined;
    switch (linux.errno(linux.clock_gettime(.MONOTONIC, &spec))) {
        .SUCCESS => {},
        else => return 0,
    }

    return @as(u64, @intCast(spec.sec)) * std.time.ms_per_s +
        @as(u64, @intCast(spec.nsec)) / std.time.ns_per_ms;
}

/// Start a pause.
///
/// Param:
/// now_ms - u64 (from nowMs)
///
/// Return:
/// - bool (true when the caller is to log it, at most once per LOG_EVERY_MS)
pub fn begin(self: *Self, now_ms: u64) bool {
    self.resume_ms = now_ms + PAUSE_MS;
    if (now_ms < self.log_after_ms) return false;

    self.log_after_ms = now_ms + LOG_EVERY_MS;

    return true;
}

/// Start a pause and stop watching the listener in epfd.
///
/// Param:
/// epfd - std.posix.fd_t (the epoll instance of the worker)
/// listener_fd - std.posix.fd_t (already in epfd)
/// data - u64 (event data the listener is registered with)
/// now_ms - u64 (from nowMs)
///
/// Return:
/// - bool (true when the caller is to log it)
pub fn beginEpoll(
    self: *Self,
    epfd: std.posix.fd_t,
    listener_fd: std.posix.fd_t,
    data: u64,
    now_ms: u64,
) bool {
    // Best effort: a listener that stays watched only costs CPU.
    _ = epollInterest(epfd, listener_fd, data, 0);

    return self.begin(now_ms);
}

/// How long the next epoll_wait may block. Watches the listener again once the
/// pause is over.
///
/// Note:
/// - Reads no clock while no pause is running.
///
/// Param:
/// epfd - std.posix.fd_t (the epoll instance of the worker)
/// listener_fd - std.posix.fd_t (already in epfd)
/// data - u64 (event data the listener is registered with)
/// max_ms - i32 (timeout when no pause is running)
///
/// Return:
/// - i32 (milliseconds, never more than max_ms)
pub fn epollWaitMs(
    self: *Self,
    epfd: std.posix.fd_t,
    listener_fd: std.posix.fd_t,
    data: u64,
    max_ms: i32,
) i32 {
    if (self.resume_ms == 0) return max_ms;

    const now_ms = nowMs();
    if (now_ms < self.resume_ms) {
        const left_ms: i32 = @intCast(@min(self.resume_ms - now_ms, PAUSE_MS));

        return @min(left_ms, max_ms);
    }

    if (epollInterest(epfd, listener_fd, data, linux.EPOLL.IN)) {
        self.resume_ms = 0;

        return max_ms;
    }

    self.resume_ms = now_ms + PAUSE_MS;

    return @min(@as(i32, PAUSE_MS), max_ms);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const pair = @import("../utils/socket/pair.zig");

const TEST_DATA: u64 = 7;

/// An epoll instance watching one end of a socket pair that is always readable,
/// the way a listener with a waiting client is.
const ReadySocket = struct {
    epfd: std.posix.fd_t,
    fds: [2]std.posix.fd_t,

    fn open() !ReadySocket {
        var fds: [2]std.posix.fd_t = undefined;
        try pair.open(std.testing.io, &fds);

        const write_rc = linux.write(fds[1], "x", 1);
        try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(write_rc));

        const epfd_rc = linux.epoll_create1(linux.EPOLL.CLOEXEC);
        try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(epfd_rc));

        const epfd: std.posix.fd_t = @intCast(epfd_rc);
        var event = linux.epoll_event{
            .events = linux.EPOLL.IN,
            .data = .{ .u64 = TEST_DATA },
        };
        const add_rc = linux.epoll_ctl(epfd, linux.EPOLL.CTL_ADD, fds[0], &event);
        try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(add_rc));

        return .{
            .epfd = epfd,
            .fds = fds,
        };
    }

    fn close(self: *const ReadySocket) void {
        _ = linux.close(self.epfd);
        _ = linux.close(self.fds[0]);
        _ = linux.close(self.fds[1]);
    }

    fn readyCount(self: *const ReadySocket) usize {
        var events: [4]linux.epoll_event = undefined;

        return linux.epoll_wait(self.epfd, &events, events.len, 0);
    }
};

test "zix multiplexers: AcceptPause, outOfResources is true for descriptors and memory" {
    const exhausted = [_]linux.E{ .MFILE, .NFILE, .NOBUFS, .NOMEM };
    for (exhausted) |errno| try std.testing.expect(outOfResources(errno));
}

test "zix multiplexers: AcceptPause, outOfResources is false for a lost client" {
    const others = [_]linux.E{ .SUCCESS, .AGAIN, .INTR, .CONNABORTED, .PERM, .PROTO };
    for (others) |errno| try std.testing.expect(!outOfResources(errno));
}

test "zix multiplexers: AcceptPause, begin asks for one log line per LOG_EVERY_MS" {
    var pause: Self = .{};

    try std.testing.expect(pause.begin(5_000));
    try std.testing.expect(!pause.begin(5_010));
    try std.testing.expect(!pause.begin(5_000 + LOG_EVERY_MS - 1));
    try std.testing.expect(pause.begin(5_000 + LOG_EVERY_MS));
}

test "zix multiplexers: AcceptPause, begin moves the resume time" {
    var pause: Self = .{};
    _ = pause.begin(5_000);

    try std.testing.expectEqual(@as(u64, 5_000 + PAUSE_MS), pause.resume_ms);
}

test "zix multiplexers: AcceptPause, epollWaitMs without a pause keeps the timeout" {
    if (comptime builtin.target.os.tag != .linux) return error.SkipZigTest;

    var pause: Self = .{};

    try std.testing.expectEqual(@as(i32, 1000), pause.epollWaitMs(-1, -1, TEST_DATA, 1000));
}

test "zix multiplexers: AcceptPause, beginEpoll silences a ready listener" {
    if (comptime builtin.target.os.tag != .linux) return error.SkipZigTest;

    const ready = try ReadySocket.open();
    defer ready.close();

    try std.testing.expectEqual(@as(usize, 1), ready.readyCount());

    var pause: Self = .{};
    _ = pause.beginEpoll(ready.epfd, ready.fds[0], TEST_DATA, nowMs());

    try std.testing.expectEqual(@as(usize, 0), ready.readyCount());
}

test "zix multiplexers: AcceptPause, epollWaitMs is short while a pause runs" {
    if (comptime builtin.target.os.tag != .linux) return error.SkipZigTest;

    const ready = try ReadySocket.open();
    defer ready.close();

    // One hour ahead, so the pause cannot end during the test.
    var pause: Self = .{};
    _ = pause.beginEpoll(ready.epfd, ready.fds[0], TEST_DATA, nowMs() + std.time.ms_per_hour);

    const wait_ms = pause.epollWaitMs(ready.epfd, ready.fds[0], TEST_DATA, 1000);

    try std.testing.expectEqual(@as(i32, PAUSE_MS), wait_ms);
    try std.testing.expectEqual(@as(usize, 0), ready.readyCount());
}

test "zix multiplexers: AcceptPause, epollWaitMs watches the listener after the pause" {
    if (comptime builtin.target.os.tag != .linux) return error.SkipZigTest;

    const ready = try ReadySocket.open();
    defer ready.close();

    // Started at 0, so the pause is long over.
    var pause: Self = .{};
    _ = pause.beginEpoll(ready.epfd, ready.fds[0], TEST_DATA, 0);

    const wait_ms = pause.epollWaitMs(ready.epfd, ready.fds[0], TEST_DATA, 1000);

    try std.testing.expectEqual(@as(i32, 1000), wait_ms);
    try std.testing.expectEqual(@as(u64, 0), pause.resume_ms);
    try std.testing.expectEqual(@as(usize, 1), ready.readyCount());
}

test "zix multiplexers: AcceptPause, epollWaitMs retries when the watch fails" {
    if (comptime builtin.target.os.tag != .linux) return error.SkipZigTest;

    var pause: Self = .{};
    _ = pause.begin(0);

    try std.testing.expectEqual(@as(i32, PAUSE_MS), pause.epollWaitMs(-1, -1, TEST_DATA, 1000));
    try std.testing.expect(pause.resume_ms != 0);
}

test "zix multiplexers: AcceptPause, PAUSE_TIMESPEC is as long as PAUSE_MS" {
    const pause_ns: u64 = @intCast(PAUSE_TIMESPEC.nsec);

    try std.testing.expectEqual(@as(@TypeOf(PAUSE_TIMESPEC.sec), 0), PAUSE_TIMESPEC.sec);
    try std.testing.expectEqual(@as(u64, PAUSE_MS), pause_ns / std.time.ns_per_ms);
}

