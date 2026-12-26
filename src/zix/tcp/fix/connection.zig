//! ZIX fix connection
//!
//! ### file: src/zix/tcp/fix/connection.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Serve one accepted FIX connection as a task of a dispatch model.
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
const builtin = @import("builtin");
const ConnArgs = @import("ConnArgs.zig");
const serve = @import("serve.zig");

// --------------------------------------------------------- //
// Private:

/// Send each reply at once. Without it the kernel holds the second reply of a
/// pipelined batch until the client acknowledges the first, about 40 ms.
///
/// Note:
/// - Best effort: a socket without TCP_NODELAY still serves the session.
fn setNoDelay(fd: std.posix.fd_t) void {
    // std.posix.TCP is void on the BSDs: TCP_NODELAY is 1 there.
    const nodelay: u32 = if (comptime std.posix.TCP != void) std.posix.TCP.NODELAY else 1;

    std.posix.setsockopt(
        fd,
        std.posix.IPPROTO.TCP,
        nodelay,
        std.mem.asBytes(&@as(c_int, 1)),
    ) catch |err| switch (err) {
        else => {},
    };
}

// --------------------------------------------------------- //
// Public:

/// Serve args.stream until the session ends. The stream is always closed.
///
/// Param:
/// args - ConnArgs (the connection and its serving knobs)
///
/// Return:
/// - void
pub fn dispatchConn(args: ConnArgs) void {
    if (comptime builtin.target.os.tag != .windows) setNoDelay(args.stream.socket.handle);

    serve.serveConn(args.stream, args.io, args.comp_id, args.opts) catch |err| switch (err) {
        // The session is over and its stream closed. There is no caller to tell.
        error.ZixFix_Serve_MessageTooLarge,
        error.ZixFix_Serve_WriteFailed,
        error.ZixFix_Serve_CompIdTooLong,
        => {},
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const wire = @import("wire.zig");
const builder = @import("builder.zig");
const msg_type = @import("msg_type.zig");
const socket_pair = @import("../../utils/socket/pair.zig");

const posix_only = builtin.target.os.tag != .windows;

fn testArgs(fd: std.posix.fd_t) ConnArgs {
    return .{
        .io = std.testing.io,
        .stream = .{
            .socket = .{
                .handle = fd,
                .address = .{ .ip4 = .unspecified(0) },
            },
        },
        .comp_id = "ZIX",
        .opts = .{},
    };
}

test "zix fix: connection, dispatchConn serves a Logon and Logout" {
    if (comptime !posix_only) return error.SkipZigTest;

    var fds: [2]std.posix.fd_t = undefined;
    try socket_pair.open(std.testing.io, &fds);
    defer _ = std.posix.system.close(fds[0]);

    var buf: [wire.MAX_MSG_SIZE]u8 = undefined;
    var len = try builder.buildMessage(&buf, "CLIENT", "ZIX", 1, msg_type.Logon, &.{});
    len += try builder.buildMessage(buf[len..], "CLIENT", "ZIX", 2, msg_type.Logout, &.{});
    _ = std.posix.system.write(fds[0], &buf, len);

    dispatchConn(testArgs(fds[1]));

    var got: [wire.MAX_MSG_SIZE]u8 = undefined;
    var filled: usize = 0;
    while (true) {
        const n = try std.posix.read(fds[0], got[filled..]);
        if (n == 0) break;

        filled += n;
    }
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, got[0..filled], "8=FIX.4.2"));
}

test "zix fix: connection, setNoDelay turns the option on" {
    if (comptime builtin.target.os.tag != .linux) return error.SkipZigTest;

    const linux = std.os.linux;
    const rc = linux.socket(linux.AF.INET, linux.SOCK.STREAM, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    const fd: std.posix.fd_t = @intCast(rc);
    defer _ = linux.close(fd);

    setNoDelay(fd);

    var value: c_int = 0;
    var len: linux.socklen_t = @sizeOf(c_int);
    const got = linux.getsockopt(
        fd,
        linux.IPPROTO.TCP,
        linux.TCP.NODELAY,
        std.mem.asBytes(&value),
        &len,
    );
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(got));
    try std.testing.expect(value != 0);
}

test "zix fix: connection, dispatchConn swallows a session error" {
    if (comptime !posix_only) return error.SkipZigTest;

    var fds: [2]std.posix.fd_t = undefined;
    try socket_pair.open(std.testing.io, &fds);
    defer _ = std.posix.system.close(fds[0]);

    const junk: [wire.MAX_MSG_SIZE * 2]u8 = @splat('x');
    _ = std.posix.system.write(fds[0], &junk, junk.len);

    dispatchConn(testArgs(fds[1]));

    var got: [16]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), try std.posix.read(fds[0], &got));
}

