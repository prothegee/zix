//! ZIX Tcp response sink
//!
//! ### file: src/zix/tcp/RespSink.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Coalescing buffer for the FrameFn replies of one connection on the .URING
//! framed path, sent as one ring send.
//!
//! ### note:
//!
//! A write larger than buf flushes the staged bytes, then goes straight to fd.
//! This is safe only because the ring keeps one connection half-duplex.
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
const frame = @import("frame.zig");

// --------------------------------------------------------- //
// Fields:

/// Connection fd, the target of a direct write.
fd: std.posix.fd_t,
/// Staging buffer, owned by the caller.
buf: []u8,
/// Bytes staged in buf.
len: usize = 0,
/// Set once a direct write fails. The caller then closes the connection.
failed: bool = false,

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// Write bytes straight to fd, mark the sink failed when the write fails.
fn writeDirect(self: *Self, bytes: []const u8) void {
    frame.writeAllDirectFD(self.fd, bytes) catch |err| switch (err) {
        error.ZixTcp_Frame_Closed,
        error.ZixTcp_Frame_ReadFailed,
        error.ZixTcp_Frame_WriteFailed,
        error.ZixTcp_Frame_BrokenPipe,
        error.ZixTcp_Frame_Empty,
        error.ZixTcp_Frame_TooLarge,
        => self.failed = true,
    };
}

// --------------------------------------------------------- //
// Public:

/// Stage bytes for the next send.
///
/// Note:
/// - Flushes first when bytes do not fit the space left.
/// - Bytes larger than buf are written straight to fd after the flush.
///
/// Param:
/// bytes - []const u8 (reply bytes)
///
/// Return:
/// - void (a failed direct write sets failed)
pub fn append(self: *Self, bytes: []const u8) void {
    if (bytes.len > self.buf.len) {
        self.flush();
        self.writeDirect(bytes);

        return;
    }

    if (self.len + bytes.len > self.buf.len) self.flush();

    @memcpy(self.buf[self.len..][0..bytes.len], bytes);
    self.len += bytes.len;
}

/// Write the staged bytes straight to fd and empty buf.
///
/// Return:
/// - void (a failed write sets failed)
pub fn flush(self: *Self) void {
    if (self.len == 0) return;

    self.writeDirect(self.buf[0..self.len]);
    self.len = 0;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const builtin = @import("builtin");
const socket_pair = @import("../utils/socket/pair.zig");

const posix_only = builtin.target.os.tag != .windows;

fn testPair() ![2]std.posix.fd_t {
    var fds: [2]std.posix.fd_t = undefined;
    try socket_pair.open(std.testing.io, &fds);

    return fds;
}

fn testClose(fds: [2]std.posix.fd_t) void {
    _ = std.posix.system.close(fds[0]);
    _ = std.posix.system.close(fds[1]);
}

/// Read exactly out.len bytes from fd.
fn testReadAll(fd: std.posix.fd_t, out: []u8) !void {
    var filled: usize = 0;
    while (filled < out.len) {
        const rc = std.posix.system.read(fd, out[filled..].ptr, out.len - filled);
        if (std.posix.errno(rc) != .SUCCESS) return error.TestReadFailed;

        const got: usize = @intCast(rc);
        if (got == 0) return error.TestClosed;

        filled += got;
    }
}

test "zix tcp: RespSink, starts empty and not failed" {
    var buf: [8]u8 = undefined;
    const sink: Self = .{
        .fd = -1,
        .buf = &buf,
    };

    try std.testing.expectEqual(@as(usize, 0), sink.len);
    try std.testing.expect(!sink.failed);
}

test "zix tcp: RespSink, append stages bytes" {
    var buf: [8]u8 = undefined;
    var sink: Self = .{
        .fd = -1,
        .buf = &buf,
    };

    sink.append("ab");
    sink.append("cd");

    try std.testing.expectEqualStrings("abcd", sink.buf[0..sink.len]);
    try std.testing.expect(!sink.failed);
}

test "zix tcp: RespSink, append fills buf exactly without a flush" {
    var buf: [4]u8 = undefined;
    var sink: Self = .{
        .fd = -1,
        .buf = &buf,
    };

    sink.append("abcd");

    try std.testing.expectEqual(@as(usize, 4), sink.len);
    try std.testing.expect(!sink.failed);
}

test "zix tcp: RespSink, append past the space left flushes first" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer testClose(fds);

    var buf: [4]u8 = undefined;
    var sink: Self = .{
        .fd = fds[0],
        .buf = &buf,
    };

    sink.append("abc");
    sink.append("de");

    var out: [3]u8 = undefined;
    try testReadAll(fds[1], &out);

    try std.testing.expectEqualStrings("abc", &out);
    try std.testing.expectEqualStrings("de", sink.buf[0..sink.len]);
}

test "zix tcp: RespSink, oversize append flushes then writes direct" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer testClose(fds);

    var buf: [4]u8 = undefined;
    var sink: Self = .{
        .fd = fds[0],
        .buf = &buf,
    };

    sink.append("ab");
    sink.append("oversize");

    var out: [10]u8 = undefined;
    try testReadAll(fds[1], &out);

    try std.testing.expectEqualStrings("aboversize", &out);
    try std.testing.expectEqual(@as(usize, 0), sink.len);
}

test "zix tcp: RespSink, flush writes the coalesced bytes and empties buf" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer testClose(fds);

    var buf: [8]u8 = undefined;
    var sink: Self = .{
        .fd = fds[0],
        .buf = &buf,
    };

    sink.append("one");
    sink.append("two");
    sink.flush();

    var out: [6]u8 = undefined;
    try testReadAll(fds[1], &out);

    try std.testing.expectEqualStrings("onetwo", &out);
    try std.testing.expectEqual(@as(usize, 0), sink.len);
}

test "zix tcp: RespSink, flush when empty is a no-op" {
    var buf: [8]u8 = undefined;
    var sink: Self = .{
        .fd = -1,
        .buf = &buf,
    };

    sink.flush();

    try std.testing.expect(!sink.failed);
}

test "zix tcp: RespSink, flush on a bad fd sets failed" {
    if (comptime !posix_only) return error.SkipZigTest;

    var buf: [8]u8 = undefined;
    var sink: Self = .{
        .fd = -1,
        .buf = &buf,
    };

    sink.append("x");
    sink.flush();

    try std.testing.expect(sink.failed);
    try std.testing.expectEqual(@as(usize, 0), sink.len);
}

test "zix tcp: RespSink, oversize append on a bad fd sets failed" {
    if (comptime !posix_only) return error.SkipZigTest;

    var buf: [2]u8 = undefined;
    var sink: Self = .{
        .fd = -1,
        .buf = &buf,
    };

    sink.append("oversize");

    try std.testing.expect(sink.failed);
}

test "zix tcp: RespSink, append with a zero-length buf writes direct" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer testClose(fds);

    var sink: Self = .{
        .fd = fds[0],
        .buf = &.{},
    };

    sink.append("z");

    var out: [1]u8 = undefined;
    try testReadAll(fds[1], &out);

    try std.testing.expectEqualStrings("z", &out);
}

