//! ZIX Utils socket poll
//!
//! ### file: src/zix/utils/socket/poll.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Readiness gate: wait until a socket can be read or written, bounded by a
//! timeout.
//!
//! ### note:
//!
//! Pair it with a plain blocking receive or send. A timed std.Io receive needs
//! Io concurrency, which the Windows backend does not have for a socket.
//! Windows needs the AFD poll of utils/windows_io.zig, which is not ported yet,
//! so waitReady reports Unsupported there.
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

// --------------------------------------------------------- //
// Private:

const IS_WINDOWS = builtin.target.os.tag == .windows;

/// AFD readable selector (POLLRDNORM | POLLRDBAND), used once windows_io lands.
const WINDOWS_POLLIN: i16 = 0x0300;

/// AFD writable selector (POLLWRNORM), used once windows_io lands.
const WINDOWS_POLLOUT: i16 = 0x0010;

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// poll failed: no memory for the descriptor table, or the network is down
    ZixUtils_SocketPoll_Failed,
    /// No readiness backend on this target (Windows until windows_io lands)
    ZixUtils_SocketPoll_Unsupported,
};

/// Readable event bit for waitReady.
pub const READABLE: i16 = if (IS_WINDOWS) WINDOWS_POLLIN else std.posix.POLL.IN;

/// Writable event bit for waitReady.
pub const WRITABLE: i16 = if (IS_WINDOWS) WINDOWS_POLLOUT else std.posix.POLL.OUT;

/// Wait until handle is ready for events, or timeout_ms elapses.
///
/// Note:
/// - A peer hangup counts as readable, so the receive that follows reports the
///   close.
/// - A negative handle is ignored by poll, so it reports not ready.
///
/// Param:
/// handle - std.posix.socket_t (the socket, from socket.handle)
/// events - i16 (READABLE or WRITABLE)
/// timeout_ms - u32 (0 checks once and returns at once)
///
/// Return:
/// - true when the socket became ready in time
/// - false when the timeout elapsed first
/// - Error.ZixUtils_SocketPoll_Failed when poll itself fails
/// - Error.ZixUtils_SocketPoll_Unsupported on Windows
pub fn waitReady(handle: std.posix.socket_t, events: i16, timeout_ms: u32) Error!bool {
    if (comptime IS_WINDOWS) return Error.ZixUtils_SocketPoll_Unsupported;

    var pending = [1]std.posix.pollfd{.{
        .fd = handle,
        .events = events,
        .revents = 0,
    }};
    const timeout: i32 = @intCast(@min(timeout_ms, @as(u32, std.math.maxInt(i32))));

    const ready = std.posix.poll(&pending, timeout) catch |err| switch (err) {
        else => return Error.ZixUtils_SocketPoll_Failed,
    };

    return ready > 0;
}

/// Whether handle has something to read inside budget_ms.
///
/// Note:
/// - A budget of 0 means no bound: it reports ready without waiting, so the
///   read that follows blocks as it would without a gate.
/// - A failed check counts as not ready, the caller reports its own timeout.
/// - Never put this in front of a buffered reader without asking the reader
///   what it already holds. Buffered bytes leave the socket quiet.
///
/// Param:
/// handle - std.posix.socket_t (the socket, from socket.handle)
/// budget_ms - u32 (0 skips the wait)
///
/// Return:
/// - true when the socket is readable, or when budget_ms is 0
/// - false when the budget elapsed first, or the check failed
pub fn readableWithin(handle: std.posix.socket_t, budget_ms: u32) bool {
    if (budget_ms == 0) return true;

    return waitReady(handle, READABLE, budget_ms) catch |err| switch (err) {
        error.ZixUtils_SocketPoll_Failed,
        error.ZixUtils_SocketPoll_Unsupported,
        => false,
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

/// Bind a loopback UDP socket on a free port.
fn testBind() !std.Io.net.Socket {
    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);

    return address.bind(std.testing.io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
}

test "zix utils socket: poll, waitReady reports a queued datagram" {
    if (comptime IS_WINDOWS) return error.SkipZigTest;

    const receiver = try testBind();
    defer receiver.close(std.testing.io);

    const sender = try testBind();
    defer sender.close(std.testing.io);

    try sender.send(std.testing.io, &receiver.address, "ready");

    try std.testing.expect(try waitReady(receiver.handle, READABLE, 3000));
}

test "zix utils socket: poll, waitReady leaves the queued datagram to receive" {
    if (comptime IS_WINDOWS) return error.SkipZigTest;

    const receiver = try testBind();
    defer receiver.close(std.testing.io);

    const sender = try testBind();
    defer sender.close(std.testing.io);

    try sender.send(std.testing.io, &receiver.address, "ready");
    _ = try waitReady(receiver.handle, READABLE, 3000);

    var buf: [16]u8 = undefined;
    const message = try receiver.receive(std.testing.io, &buf);

    try std.testing.expectEqualStrings("ready", message.data);
}

test "zix utils socket: poll, waitReady on an idle socket is not ready" {
    if (comptime IS_WINDOWS) return error.SkipZigTest;

    const idle = try testBind();
    defer idle.close(std.testing.io);

    try std.testing.expect(!try waitReady(idle.handle, READABLE, 50));
}

test "zix utils socket: poll, waitReady with a zero timeout returns at once" {
    if (comptime IS_WINDOWS) return error.SkipZigTest;

    const idle = try testBind();
    defer idle.close(std.testing.io);

    try std.testing.expect(!try waitReady(idle.handle, READABLE, 0));
}

test "zix utils socket: poll, waitReady reports an idle socket writable" {
    if (comptime IS_WINDOWS) return error.SkipZigTest;

    const idle = try testBind();
    defer idle.close(std.testing.io);

    try std.testing.expect(try waitReady(idle.handle, WRITABLE, 1000));
}

test "zix utils socket: poll, waitReady on a negative handle is not ready" {
    if (comptime IS_WINDOWS) return error.SkipZigTest;

    try std.testing.expect(!try waitReady(-1, READABLE, 0));
}

test "zix utils socket: poll, readableWithin with a zero budget is ready" {
    if (comptime IS_WINDOWS) return error.SkipZigTest;

    const idle = try testBind();
    defer idle.close(std.testing.io);

    try std.testing.expect(readableWithin(idle.handle, 0));
}

test "zix utils socket: poll, readableWithin on an idle socket is not ready" {
    if (comptime IS_WINDOWS) return error.SkipZigTest;

    const idle = try testBind();
    defer idle.close(std.testing.io);

    try std.testing.expect(!readableWithin(idle.handle, 50));
}

test "zix utils socket: poll, readableWithin reports a queued datagram" {
    if (comptime IS_WINDOWS) return error.SkipZigTest;

    const receiver = try testBind();
    defer receiver.close(std.testing.io);

    const sender = try testBind();
    defer sender.close(std.testing.io);

    try sender.send(std.testing.io, &receiver.address, "x");

    try std.testing.expect(readableWithin(receiver.handle, 3000));
}

test "zix utils socket: poll, READABLE and WRITABLE differ" {
    try std.testing.expect(READABLE != WRITABLE);
}

