//! ZIX Udp datagram socket
//!
//! ### file: src/zix/udp/datagram/socket.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Opens, tunes, and closes the raw dual-stack UDP socket of the raw server.
//!
//! ### note:
//!
//! Linux only: socket and bind are raw syscalls. Other targets bind through
//! std.Io instead, so open reports SocketFailed there.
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
const address = @import("address.zig");

// --------------------------------------------------------- //
// Private:

const IS_LINUX = builtin.target.os.tag == .linux;

/// Set one c_int socket option, best effort.
fn setIntOption(fd: std.posix.socket_t, level: i32, name: u32, value: c_int) void {
    const bytes = std.mem.toBytes(value);

    std.posix.setsockopt(fd, level, name, &bytes) catch |err| switch (err) {
        // Best effort: the kernel keeps its default for this option.
        else => {},
    };
}

/// Clamp a byte count into a c_int socket option value.
fn bufferValue(bytes: usize) c_int {
    return @intCast(@min(bytes, std.math.maxInt(c_int)));
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// socket() failed, or the target has no raw socket path
    ZixUdp_Socket_SocketFailed,
    /// SO_REUSEPORT was refused
    ZixUdp_Socket_ReusePortFailed,
    /// bind() failed
    ZixUdp_Socket_BindFailed,
    /// E.Q.: error.ZixUdp_Address_ParseFailed
    ZixUdp_Socket_ParseFailed,
};

/// Open a bound dual-stack UDP socket.
///
/// Note:
/// - IPV6_V6ONLY is cleared, so a socket bound to "::" also takes IPv4.
/// - reuse sets SO_REUSEADDR and SO_REUSEPORT, so many workers bind the same
///   port and the kernel spreads datagrams across them.
///
/// Param:
/// ip - []const u8 (bind address text)
/// port - u16 (bind port, 0 picks a free one)
/// reuse - bool (join a SO_REUSEPORT group)
///
/// Return:
/// - std.posix.socket_t (caller closes it with close)
/// - Error.ZixUdp_Socket_ParseFailed when ip is not an address
/// - Error.ZixUdp_Socket_SocketFailed when socket() fails, or off Linux
/// - Error.ZixUdp_Socket_ReusePortFailed when SO_REUSEPORT is refused
/// - Error.ZixUdp_Socket_BindFailed when bind() fails
pub fn open(ip: []const u8, port: u16, reuse: bool) Error!std.posix.socket_t {
    if (comptime !IS_LINUX) return Error.ZixUdp_Socket_SocketFailed;

    var bind_addr = address.parseBind(ip, port) catch |err| switch (err) {
        error.ZixUdp_Address_ParseFailed => return Error.ZixUdp_Socket_ParseFailed,
    };

    const rc = linux.socket(linux.AF.INET6, linux.SOCK.DGRAM, linux.IPPROTO.UDP);
    switch (linux.errno(rc)) {
        .SUCCESS => {},
        else => return Error.ZixUdp_Socket_SocketFailed,
    }

    const fd: std.posix.socket_t = @intCast(rc);
    errdefer close(fd);

    setIntOption(fd, linux.IPPROTO.IPV6, linux.IPV6.V6ONLY, 0);

    if (reuse) {
        setIntOption(fd, linux.SOL.SOCKET, linux.SO.REUSEADDR, 1);

        const one = std.mem.toBytes(@as(c_int, 1));
        std.posix.setsockopt(
            fd,
            linux.SOL.SOCKET,
            linux.SO.REUSEPORT,
            &one,
        ) catch |err| switch (err) {
            else => return Error.ZixUdp_Socket_ReusePortFailed,
        };
    }

    const bind_rc = linux.bind(fd, @ptrCast(&bind_addr), address.SOCKADDR_IN6_LEN);
    switch (linux.errno(bind_rc)) {
        .SUCCESS => {},
        else => return Error.ZixUdp_Socket_BindFailed,
    }

    return fd;
}

/// Request larger kernel socket buffers, so a burst between two recvmmsg
/// batches is held instead of dropped.
///
/// Note:
/// - The kernel caps each request at net.core.rmem_max and wmem_max, an
///   oversized request is clamped, never an error.
///
/// Param:
/// fd - std.posix.socket_t (open UDP socket)
/// rcvbuf - usize (requested SO_RCVBUF in bytes, 0 skips it)
/// sndbuf - usize (requested SO_SNDBUF in bytes, 0 skips it)
///
/// Return:
/// - void
pub fn setSocketBuffers(fd: std.posix.socket_t, rcvbuf: usize, sndbuf: usize) void {
    if (comptime !IS_LINUX) return;

    if (rcvbuf > 0) setIntOption(fd, linux.SOL.SOCKET, linux.SO.RCVBUF, bufferValue(rcvbuf));
    if (sndbuf > 0) setIntOption(fd, linux.SOL.SOCKET, linux.SO.SNDBUF, bufferValue(sndbuf));
}

/// Close a socket from open.
///
/// Param:
/// fd - std.posix.socket_t (socket from open)
///
/// Return:
/// - void
pub fn close(fd: std.posix.socket_t) void {
    if (comptime !IS_LINUX) return;

    _ = linux.close(fd);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

/// Read one c_int socket option, null when the syscall fails.
fn testGetIntOption(fd: std.posix.socket_t, level: i32, name: u32) ?c_int {
    var value: c_int = 0;
    var len: u32 = @sizeOf(c_int);
    const rc = linux.getsockopt(fd, level, name, @ptrCast(&value), &len);
    if (linux.errno(rc) != .SUCCESS) return null;

    return value;
}

/// Port a raw socket is bound to.
fn testBoundPort(fd: std.posix.socket_t) !u16 {
    var bound: std.posix.sockaddr.in6 = undefined;
    var len: std.posix.socklen_t = address.SOCKADDR_IN6_LEN;
    const rc = linux.getsockname(fd, @ptrCast(&bound), &len);
    if (linux.errno(rc) != .SUCCESS) return error.TestGetsocknameFailed;

    return std.mem.bigToNative(u16, bound.port);
}

test "zix udp datagram: socket, open binds a loopback socket" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    const fd = try open("127.0.0.1", 0, false);
    defer close(fd);

    try std.testing.expect(try testBoundPort(fd) != 0);
}

test "zix udp datagram: socket, open clears IPV6_V6ONLY" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    const fd = try open("::", 0, false);
    defer close(fd);

    const value = testGetIntOption(fd, linux.IPPROTO.IPV6, linux.IPV6.V6ONLY) orelse
        return error.SkipZigTest;

    try std.testing.expectEqual(@as(c_int, 0), value);
}

test "zix udp datagram: socket, open with reuse sets SO_REUSEPORT" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    const fd = try open("127.0.0.1", 0, true);
    defer close(fd);

    const value = testGetIntOption(fd, linux.SOL.SOCKET, linux.SO.REUSEPORT) orelse
        return error.SkipZigTest;

    try std.testing.expect(value != 0);
}

test "zix udp datagram: socket, two reuse sockets share one port" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    const first = try open("127.0.0.1", 0, true);
    defer close(first);

    const second = try open("127.0.0.1", try testBoundPort(first), true);
    defer close(second);

    try std.testing.expectEqual(try testBoundPort(first), try testBoundPort(second));
}

test "zix udp datagram: socket, a taken port without reuse is BindFailed" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    const first = try open("127.0.0.1", 0, false);
    defer close(first);

    try std.testing.expectError(
        Error.ZixUdp_Socket_BindFailed,
        open("127.0.0.1", try testBoundPort(first), false),
    );
}

test "zix udp datagram: socket, a non-local address is BindFailed" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    try std.testing.expectError(Error.ZixUdp_Socket_BindFailed, open("192.0.2.1", 0, false));
}

test "zix udp datagram: socket, a host name is ParseFailed" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    try std.testing.expectError(Error.ZixUdp_Socket_ParseFailed, open("localhost", 0, false));
}

test "zix udp datagram: socket, setSocketBuffers raises SO_RCVBUF" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    const fd = try open("::1", 0, false);
    defer close(fd);

    const before = testGetIntOption(fd, linux.SOL.SOCKET, linux.SO.RCVBUF) orelse
        return error.SkipZigTest;

    setSocketBuffers(fd, 4 * 1024 * 1024, 4 * 1024 * 1024);

    const after = testGetIntOption(fd, linux.SOL.SOCKET, linux.SO.RCVBUF) orelse
        return error.SkipZigTest;

    try std.testing.expect(after >= before);
}

test "zix udp datagram: socket, setSocketBuffers with zero keeps the kernel default" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    const fd = try open("::1", 0, false);
    defer close(fd);

    const before = testGetIntOption(fd, linux.SOL.SOCKET, linux.SO.RCVBUF) orelse
        return error.SkipZigTest;

    setSocketBuffers(fd, 0, 0);

    const after = testGetIntOption(fd, linux.SOL.SOCKET, linux.SO.RCVBUF) orelse
        return error.SkipZigTest;

    try std.testing.expectEqual(before, after);
}

test "zix udp datagram: socket, bufferValue clamps past the c_int max" {
    const clamped = bufferValue(std.math.maxInt(usize));

    try std.testing.expectEqual(@as(c_int, std.math.maxInt(c_int)), clamped);
}

test "zix udp datagram: socket, bufferValue keeps a small value" {
    try std.testing.expectEqual(@as(c_int, 4096), bufferValue(4096));
}

