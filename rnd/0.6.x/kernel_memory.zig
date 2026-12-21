//! Kernel memory per socket
//!
//! ### file: rnd/0.6.x/kernel_memory.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Opens many idle sockets in one epoll and reports how much memory the kernel
//! takes for each one. No server buffer is involved.
//!
//! ### note:
//!
//! Linux only. Run from the repo root, mode is tcp or udp, count is in sockets:
//! `zig run -OReleaseFast -lc rnd/0.6.x/kernel_memory.zig -- tcp 100000`.
//! A tcp connection opens both ends on this host, so it counts as two sockets.
//! Use 100000 or more, a smaller count drowns in the noise of the host. The run
//! stops early when MemAvailable drops under 3 GiB.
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
const linux = std.os.linux;

// --------------------------------------------------------- //
// Private:

/// The run stops when MemAvailable drops under this many KiB.
const MIN_AVAILABLE_KIB: u64 = 3 * 1024 * 1024;

/// Sockets opened between two MemAvailable checks.
const CHECK_EVERY: usize = 10_000;

/// Connections per loopback address, below the default ephemeral port range.
const CONNS_PER_ADDRESS: usize = 20_000;

/// First loopback address of the tcp mode: 127.0.1.1.
const FIRST_ADDRESS: u32 = 0x7f000101;

const Mode = enum { tcp, udp };

const Memory = struct {
    available_kib: u64,
    slab_kib: u64,
};

/// Value of one /proc/meminfo field in KiB, null when the field is missing.
fn meminfoField(text: []const u8, name: []const u8) ?u64 {
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, name)) continue;
        if (line.len == name.len or line[name.len] != ':') continue;

        var words = std.mem.tokenizeScalar(u8, line[name.len + 1 ..], ' ');
        const value = words.next() orelse return null;

        return std.fmt.parseInt(u64, value, 10) catch |err| switch (err) {
            else => null,
        };
    }

    return null;
}

fn readMemory(io: std.Io) !Memory {
    var buf: [8192]u8 = undefined;
    const text = try std.Io.Dir.cwd().readFile(io, "/proc/meminfo", &buf);

    return .{
        .available_kib = meminfoField(text, "MemAvailable") orelse return error.NoMemAvailable,
        .slab_kib = meminfoField(text, "Slab") orelse return error.NoSlab,
    };
}

/// Average growth per socket in bytes, 0 when the memory did not grow.
fn bytesPerSocket(grown_kib: u64, sockets: usize) u64 {
    if (sockets == 0) return 0;

    return grown_kib * 1024 / sockets;
}

/// Loopback address of connection index, in network byte order.
fn loopbackAddress(index: usize) u32 {
    const offset: u32 = @intCast(index / CONNS_PER_ADDRESS);

    return std.mem.nativeToBig(u32, FIRST_ADDRESS + offset);
}

fn check(rc: usize, what: []const u8) !usize {
    const code = linux.errno(rc);
    if (code == .SUCCESS) return rc;

    std.debug.print("{s} failed: {t}\n", .{ what, code });

    return error.SyscallFailed;
}

fn openSocket(kind: u32) !i32 {
    return @intCast(try check(linux.socket(linux.AF.INET, kind, 0), "socket"));
}

fn watch(epfd: i32, fd: i32) !void {
    var event: linux.epoll_event = .{
        .events = linux.EPOLL.IN,
        .data = .{ .fd = fd },
    };
    _ = try check(linux.epoll_ctl(epfd, linux.EPOLL.CTL_ADD, fd, &event), "epoll_ctl");
}

/// Listen on every address at a free port and return the listener.
fn openListener(port: *u16) !i32 {
    const fd = try openSocket(linux.SOCK.STREAM);

    var address: linux.sockaddr.in = .{
        .port = 0,
        .addr = 0,
    };
    var len: linux.socklen_t = @sizeOf(linux.sockaddr.in);
    _ = try check(linux.bind(fd, @ptrCast(&address), len), "bind");
    _ = try check(linux.listen(fd, 128), "listen");
    _ = try check(linux.getsockname(fd, @ptrCast(&address), &len), "getsockname");

    port.* = address.port;

    return fd;
}

/// Open one idle tcp connection. Only the accepted end is watched.
fn openConnection(epfd: i32, listener: i32, port: u16, index: usize) !void {
    const client = try openSocket(linux.SOCK.STREAM);

    var address: linux.sockaddr.in = .{
        .port = port,
        .addr = loopbackAddress(index),
    };
    const len: linux.socklen_t = @sizeOf(linux.sockaddr.in);
    _ = try check(linux.connect(client, @ptrCast(&address), len), "connect");

    const accepted: i32 = @intCast(try check(linux.accept4(listener, null, null, 0), "accept4"));
    try watch(epfd, accepted);
}

/// Open up to count sockets and return how many are open.
fn openIdle(io: std.Io, mode: Mode, count: usize) !usize {
    const epfd: i32 = @intCast(try check(linux.epoll_create1(0), "epoll_create1"));

    var port: u16 = 0;
    const listener: i32 = if (mode == .tcp) try openListener(&port) else -1;
    const step: usize = if (mode == .tcp) 2 else 1;

    var opened: usize = 0;
    while (opened + step <= count) : (opened += step) {
        if (opened % CHECK_EVERY == 0) {
            const memory = try readMemory(io);
            if (memory.available_kib < MIN_AVAILABLE_KIB) {
                std.debug.print("stopped early: low memory\n", .{});

                break;
            }
        }

        switch (mode) {
            .tcp => try openConnection(epfd, listener, port, opened / step),
            .udp => try watch(epfd, try openSocket(linux.SOCK.DGRAM)),
        }
    }

    return opened;
}

// --------------------------------------------------------- //
// Public:

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 3) {
        std.debug.print("usage: kernel_memory <tcp|udp> <sockets>\n", .{});

        return error.BadUsage;
    }

    const mode = std.meta.stringToEnum(Mode, args[1]) orelse return error.BadMode;
    const count = try std.fmt.parseInt(usize, args[2], 10);

    const before = try readMemory(init.io);
    const opened = try openIdle(init.io, mode, count);
    const after = try readMemory(init.io);

    const available_kib = before.available_kib -| after.available_kib;
    const slab_kib = after.slab_kib -| before.slab_kib;

    std.debug.print(
        "{t}: {d} sockets, MemAvailable -{d} MiB ({d} B each), Slab +{d} MiB ({d} B each)\n",
        .{
            mode,
            opened,
            available_kib / 1024,
            bytesPerSocket(available_kib, opened),
            slab_kib / 1024,
            bytesPerSocket(slab_kib, opened),
        },
    );
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const SAMPLE = "MemTotal:       32168960 kB\nMemAvailable:   19178496 kB\nSlab:  1024 kB\n";

test "zix rnd: kernel_memory, meminfoField reads a field" {
    try std.testing.expectEqual(@as(?u64, 19178496), meminfoField(SAMPLE, "MemAvailable"));
    try std.testing.expectEqual(@as(?u64, 1024), meminfoField(SAMPLE, "Slab"));
}

test "zix rnd: kernel_memory, meminfoField of a missing field is null" {
    try std.testing.expectEqual(@as(?u64, null), meminfoField(SAMPLE, "SReclaimable"));
}

test "zix rnd: kernel_memory, meminfoField of a name prefix is null" {
    try std.testing.expectEqual(@as(?u64, null), meminfoField(SAMPLE, "Mem"));
}

test "zix rnd: kernel_memory, bytesPerSocket averages the growth" {
    try std.testing.expectEqual(@as(u64, 2048), bytesPerSocket(200, 100));
}

test "zix rnd: kernel_memory, bytesPerSocket without sockets is 0" {
    try std.testing.expectEqual(@as(u64, 0), bytesPerSocket(200, 0));
}

test "zix rnd: kernel_memory, loopbackAddress moves on past the port range" {
    const first = std.mem.nativeToBig(u32, FIRST_ADDRESS);
    const second = std.mem.nativeToBig(u32, FIRST_ADDRESS + 1);

    try std.testing.expectEqual(first, loopbackAddress(CONNS_PER_ADDRESS - 1));
    try std.testing.expectEqual(second, loopbackAddress(CONNS_PER_ADDRESS));
}

