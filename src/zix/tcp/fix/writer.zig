//! ZIX fix writer
//!
//! ### file: src/zix/tcp/fix/writer.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Write path of one FIX connection: staged into the ring sink when the .URING
//! worker installed one, otherwise written through std.Io.
//!
//! ### note:
//!
//! tl_resp_sink is set only by the Linux ring worker, around one dispatch pass.
//! writeAllDirectFD is a raw POSIX write, used by that sink and the ring
//! heartbeat only.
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
const RespSink = @import("RespSink.zig");

// --------------------------------------------------------- //
// Private:

const OS = builtin.target.os.tag;

/// Writer buffer of one std.Io write. Larger data drains straight through.
const IO_WRITE_BUF_SIZE: usize = 256;

/// Write data through a std.Io stream over fd, then flush.
fn writeAllIo(io: std.Io, fd: std.posix.fd_t, data: []const u8) Error!void {
    const stream: std.Io.net.Stream = .{
        .socket = .{
            .handle = fd,
            .address = .{ .ip4 = .unspecified(0) },
        },
    };
    var buf: [IO_WRITE_BUF_SIZE]u8 = undefined;
    var stream_writer = stream.writer(io, &buf);

    stream_writer.interface.writeAll(data) catch |err| switch (err) {
        error.WriteFailed => return Error.ZixFix_Writer_BrokenPipe,
    };
    stream_writer.interface.flush() catch |err| switch (err) {
        error.WriteFailed => return Error.ZixFix_Writer_BrokenPipe,
    };
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The peer is gone or the write failed
    ZixFix_Writer_BrokenPipe,
};

/// Reply sink of the ring connection served on this thread. Null elsewhere.
pub threadlocal var tl_resp_sink: ?*RespSink = null;

/// Write all of data straight to fd with POSIX write.
///
/// Param:
/// fd - std.posix.fd_t (connected socket)
/// data - []const u8 (bytes to write)
///
/// Return:
/// - void
/// - Error.ZixFix_Writer_BrokenPipe when a write fails or writes nothing
pub fn writeAllDirectFD(fd: std.posix.fd_t, data: []const u8) Error!void {
    var remaining = data;
    while (remaining.len > 0) {
        const rc = std.posix.system.write(fd, remaining.ptr, remaining.len);
        switch (std.posix.errno(rc)) {
            .SUCCESS => {
                const written: usize = @intCast(rc);
                if (written == 0) return Error.ZixFix_Writer_BrokenPipe;

                remaining = remaining[written..];
            },
            .INTR => continue,
            else => return Error.ZixFix_Writer_BrokenPipe,
        }
    }
}

/// Write data to the connection.
///
/// Note:
/// - With tl_resp_sink set, data is staged for the next coalesced ring send.
///
/// Param:
/// io - std.Io (io of the connection, used without a sink)
/// fd - std.posix.fd_t (connected socket)
/// data - []const u8 (bytes to write)
///
/// Return:
/// - void
/// - Error.ZixFix_Writer_BrokenPipe when the write or the sink failed
pub fn writeAllFD(io: std.Io, fd: std.posix.fd_t, data: []const u8) Error!void {
    if (comptime OS != .windows) {
        if (tl_resp_sink) |sink| {
            sink.append(data);
            if (sink.failed) return Error.ZixFix_Writer_BrokenPipe;

            return;
        }
    }

    return writeAllIo(io, fd, data);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const socket_pair = @import("../../utils/socket/pair.zig");

const posix_only = OS != .windows;

fn testPair() ![2]std.posix.fd_t {
    var fds: [2]std.posix.fd_t = undefined;
    try socket_pair.open(std.testing.io, &fds);

    return fds;
}

fn testClose(fd: std.posix.fd_t) void {
    _ = std.posix.system.close(fd);
}

test "zix fix: writer, writeAllDirectFD delivers every byte" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer testClose(fds[0]);
    defer testClose(fds[1]);

    try writeAllDirectFD(fds[1], "8=FIX.4.2\x01");

    var buf: [16]u8 = undefined;
    const len = try std.posix.read(fds[0], &buf);
    try std.testing.expectEqualStrings("8=FIX.4.2\x01", buf[0..len]);
}

test "zix fix: writer, writeAllDirectFD to a closed peer is BrokenPipe" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer testClose(fds[1]);
    testClose(fds[0]);

    try std.testing.expectError(
        Error.ZixFix_Writer_BrokenPipe,
        writeAllDirectFD(fds[1], "x"),
    );
}

test "zix fix: writer, writeAllFD without a sink writes through io" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer testClose(fds[0]);
    defer testClose(fds[1]);

    try writeAllFD(std.testing.io, fds[1], "35=0\x01");

    var buf: [16]u8 = undefined;
    const len = try std.posix.read(fds[0], &buf);
    try std.testing.expectEqualStrings("35=0\x01", buf[0..len]);
}

test "zix fix: writer, writeAllFD past the io buffer delivers every byte" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer testClose(fds[0]);
    defer testClose(fds[1]);

    const data: [IO_WRITE_BUF_SIZE * 3]u8 = @splat('z');
    try writeAllFD(std.testing.io, fds[1], &data);

    var buf: [IO_WRITE_BUF_SIZE * 3]u8 = undefined;
    var filled: usize = 0;
    while (filled < buf.len) filled += try std.posix.read(fds[0], buf[filled..]);
    try std.testing.expectEqualSlices(u8, &data, &buf);
}

test "zix fix: writer, writeAllFD to a closed peer is BrokenPipe" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer testClose(fds[1]);
    testClose(fds[0]);

    try std.testing.expectError(
        Error.ZixFix_Writer_BrokenPipe,
        writeAllFD(std.testing.io, fds[1], "x"),
    );
}

test "zix fix: writer, writeAllFD with a sink stages the bytes" {
    if (comptime !posix_only) return error.SkipZigTest;

    var buf: [16]u8 = undefined;
    var sink: RespSink = .{
        .fd = -1,
        .buf = &buf,
    };
    tl_resp_sink = &sink;
    defer tl_resp_sink = null;

    try writeAllFD(std.testing.io, -1, "abc");

    try std.testing.expectEqualStrings("abc", sink.buf[0..sink.len]);
}

test "zix fix: writer, writeAllFD with a failed sink is BrokenPipe" {
    if (comptime !posix_only) return error.SkipZigTest;

    var buf: [4]u8 = undefined;
    var sink: RespSink = .{
        .fd = -1,
        .buf = &buf,
    };
    tl_resp_sink = &sink;
    defer tl_resp_sink = null;

    try std.testing.expectError(
        Error.ZixFix_Writer_BrokenPipe,
        writeAllFD(std.testing.io, -1, "longer than four"),
    );
    try std.testing.expect(sink.failed);
}

