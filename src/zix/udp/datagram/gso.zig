//! ZIX Udp datagram gso
//!
//! ### file: src/zix/udp/datagram/gso.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! UDP GSO (UDP_SEGMENT): group same-peer replies and send each group as one
//! sendmsg the kernel splits into wire datagrams.
//!
//! ### note:
//!
//! A group is a run of replies to one peer where every reply but the last is
//! exactly the first reply's size, and the last is no larger. The kernel caps
//! a group at 64 segments and 64 KiB. Linux 4.18+ only, probe first.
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

/// Kernel cap on segments in one GSO send.
const MAX_SEGMENTS: usize = 64;

/// Kernel cap on bytes in one GSO send.
const MAX_BYTES: usize = 65_535;

/// Whether two addresses name the same peer (address bytes and port).
fn sameAddr(first: std.posix.sockaddr.in6, second: std.posix.sockaddr.in6) bool {
    return first.port == second.port and std.mem.eql(u8, &first.addr, &second.addr);
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// sendmsg failed, or the target has no raw send path
    ZixUdp_Gso_SendFailed,
};

/// Byte length of one UDP_SEGMENT control message: the cmsghdr and a u16.
pub const CMSG_LEN: usize = @sizeOf(linux.cmsghdr) + @sizeOf(u16);

/// One UDP_SEGMENT control message. extern and usize-aligned, so the u16
/// lands where the kernel reads it, right after the cmsghdr.
pub const Control = extern struct {
    hdr: linux.cmsghdr,
    seg: u16,
};

/// Build the control message for seg_size-byte segments.
///
/// Param:
/// seg_size - u16 (wire datagram size, the last one may be shorter)
///
/// Return:
/// - Control
pub fn control(seg_size: u16) Control {
    return .{
        .hdr = .{
            .len = CMSG_LEN,
            .level = linux.IPPROTO.UDP,
            .type = linux.UDP.SEGMENT,
        },
        .seg = seg_size,
    };
}

/// Length of the GSO group starting at index.
///
/// Param:
/// iovs - []const std.posix.iovec (queued replies)
/// names - []const std.posix.sockaddr.in6 (destination per reply)
/// index - usize (first reply of the group, below iovs.len)
///
/// Return:
/// - usize (replies in the group, at least 1)
pub fn groupLen(
    iovs: []const std.posix.iovec,
    names: []const std.posix.sockaddr.in6,
    index: usize,
) usize {
    const seg_len = iovs[index].len;

    var next = index + 1;
    var total = seg_len;
    var segments: usize = 1;
    while (next < iovs.len and
        sameAddr(names[next], names[index]) and
        iovs[next - 1].len == seg_len and
        iovs[next].len <= seg_len and
        segments < MAX_SEGMENTS and
        total + iovs[next].len <= MAX_BYTES)
    {
        total += iovs[next].len;
        segments += 1;
        next += 1;
    }

    return next - index;
}

/// Send one contiguous buffer to dest.
///
/// Note:
/// - seg_size 0 sends the buffer as one datagram. Otherwise a UDP_SEGMENT
///   control message asks the kernel to split it into seg_size-byte datagrams.
///
/// Param:
/// fd - std.posix.socket_t (bound UDP socket)
/// bytes - []const u8 (the whole group, back to back)
/// seg_size - u16 (segment size, 0 for no split)
/// dest - *const std.posix.sockaddr.in6 (destination)
///
/// Return:
/// - void
/// - Error.ZixUdp_Gso_SendFailed when sendmsg fails, or off Linux
pub fn sendSegments(
    fd: std.posix.socket_t,
    bytes: []const u8,
    seg_size: u16,
    dest: *const std.posix.sockaddr.in6,
) Error!void {
    if (comptime !IS_LINUX) return Error.ZixUdp_Gso_SendFailed;

    var iov: std.posix.iovec_const = .{
        .base = bytes.ptr,
        .len = bytes.len,
    };
    var segment_control = control(seg_size);

    var message: linux.msghdr_const = .{
        .name = @ptrCast(dest),
        .namelen = address.SOCKADDR_IN6_LEN,
        .iov = @ptrCast(&iov),
        .iovlen = 1,
        .control = null,
        .controllen = 0,
        .flags = 0,
    };
    if (seg_size > 0) {
        message.control = &segment_control;
        message.controllen = CMSG_LEN;
    }

    while (true) {
        const rc = linux.sendmsg(fd, &message, 0);
        switch (linux.errno(rc)) {
            .SUCCESS => return,
            .INTR => continue,
            else => return Error.ZixUdp_Gso_SendFailed,
        }
    }
}

/// Whether the kernel supports UDP GSO on fd.
///
/// Note:
/// - Sets the socket-wide segment size to 0, the send path uses a
///   per-message control message instead.
///
/// Param:
/// fd - std.posix.socket_t (open UDP socket)
///
/// Return:
/// - true on Linux 4.18+
/// - false when the option is missing, or off Linux
pub fn probe(fd: std.posix.socket_t) bool {
    if (comptime !IS_LINUX) return false;

    const zero: c_int = 0;
    std.posix.setsockopt(
        fd,
        linux.IPPROTO.UDP,
        linux.UDP.SEGMENT,
        std.mem.asBytes(&zero),
    ) catch |err| switch (err) {
        else => return false,
    };

    return true;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const socket = @import("socket.zig");
const RecvBatch = @import("RecvBatch.zig");

var test_byte: [1]u8 = .{0};

fn testPeer(port: u16) std.posix.sockaddr.in6 {
    var peer = std.mem.zeroes(std.posix.sockaddr.in6);
    peer.port = port;

    return peer;
}

fn testIov(len: usize) std.posix.iovec {
    return .{
        .base = &test_byte,
        .len = len,
    };
}

/// Port a raw socket is bound to.
fn testBoundPort(fd: std.posix.socket_t) !u16 {
    var bound: std.posix.sockaddr.in6 = undefined;
    var len: std.posix.socklen_t = address.SOCKADDR_IN6_LEN;
    const rc = linux.getsockname(fd, @ptrCast(&bound), &len);
    if (linux.errno(rc) != .SUCCESS) return error.TestGetsocknameFailed;

    return std.mem.bigToNative(u16, bound.port);
}

test "zix udp datagram: gso, CMSG_LEN is the header plus a u16" {
    try std.testing.expectEqual(@sizeOf(linux.cmsghdr) + 2, CMSG_LEN);
}

test "zix udp datagram: gso, control carries UDP_SEGMENT and the size" {
    const built = control(1200);

    try std.testing.expectEqual(CMSG_LEN, built.hdr.len);
    try std.testing.expectEqual(@as(i32, linux.IPPROTO.UDP), built.hdr.level);
    try std.testing.expectEqual(@as(i32, linux.UDP.SEGMENT), built.hdr.type);
    try std.testing.expectEqual(@as(u16, 1200), built.seg);
}

test "zix udp datagram: gso, sameAddr matches one peer" {
    try std.testing.expect(sameAddr(testPeer(1), testPeer(1)));
}

test "zix udp datagram: gso, sameAddr tells two ports apart" {
    try std.testing.expect(!sameAddr(testPeer(1), testPeer(2)));
}

test "zix udp datagram: gso, groupLen of a single reply is 1" {
    const iovs = [_]std.posix.iovec{testIov(1200)};
    const names = [_]std.posix.sockaddr.in6{testPeer(1)};

    try std.testing.expectEqual(@as(usize, 1), groupLen(&iovs, &names, 0));
}

test "zix udp datagram: gso, groupLen takes a shorter final segment" {
    const iovs = [_]std.posix.iovec{
        testIov(1200),
        testIov(1200),
        testIov(800),
    };
    const peer = testPeer(1);
    const names = [_]std.posix.sockaddr.in6{
        peer,
        peer,
        peer,
    };

    try std.testing.expectEqual(@as(usize, 3), groupLen(&iovs, &names, 0));
}

test "zix udp datagram: gso, groupLen stops after a short segment that is not last" {
    const iovs = [_]std.posix.iovec{
        testIov(1200),
        testIov(800),
        testIov(1200),
    };
    const peer = testPeer(1);
    const names = [_]std.posix.sockaddr.in6{
        peer,
        peer,
        peer,
    };

    try std.testing.expectEqual(@as(usize, 2), groupLen(&iovs, &names, 0));
    try std.testing.expectEqual(@as(usize, 1), groupLen(&iovs, &names, 2));
}

test "zix udp datagram: gso, groupLen breaks at a different peer" {
    const iovs = [_]std.posix.iovec{
        testIov(1200),
        testIov(1200),
    };
    const names = [_]std.posix.sockaddr.in6{
        testPeer(1),
        testPeer(2),
    };

    try std.testing.expectEqual(@as(usize, 1), groupLen(&iovs, &names, 0));
}

test "zix udp datagram: gso, groupLen rejects a larger following segment" {
    const iovs = [_]std.posix.iovec{
        testIov(800),
        testIov(1200),
    };
    const peer = testPeer(1);
    const names = [_]std.posix.sockaddr.in6{
        peer,
        peer,
    };

    try std.testing.expectEqual(@as(usize, 1), groupLen(&iovs, &names, 0));
}

test "zix udp datagram: gso, groupLen stops past MAX_SEGMENTS" {
    var iovs: [MAX_SEGMENTS + 1]std.posix.iovec = @splat(testIov(10));
    var names: [MAX_SEGMENTS + 1]std.posix.sockaddr.in6 = @splat(testPeer(1));

    try std.testing.expectEqual(MAX_SEGMENTS, groupLen(&iovs, &names, 0));
}

test "zix udp datagram: gso, groupLen stops past MAX_BYTES" {
    var iovs: [3]std.posix.iovec = @splat(testIov(30_000));
    var names: [3]std.posix.sockaddr.in6 = @splat(testPeer(1));

    try std.testing.expectEqual(@as(usize, 2), groupLen(&iovs, &names, 0));
}

test "zix udp datagram: gso, probe accepts a fresh UDP socket" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    const fd = try socket.open("127.0.0.1", 0, false);
    defer socket.close(fd);

    // UDP_SEGMENT exists since Linux 4.18.
    try std.testing.expect(probe(fd));
}

test "zix udp datagram: gso, sendSegments on a bad descriptor is SendFailed" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    const dest = try address.parseBind("127.0.0.1", 9);

    try std.testing.expectError(Error.ZixUdp_Gso_SendFailed, sendSegments(-1, "x", 0, &dest));
}

test "zix udp datagram: gso, sendSegments without a segment size sends one datagram" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    const receiver = try socket.open("127.0.0.1", 0, false);
    defer socket.close(receiver);

    const sender = try socket.open("127.0.0.1", 0, false);
    defer socket.close(sender);

    const dest = try address.parseBind("127.0.0.1", try testBoundPort(receiver));
    try sendSegments(sender, "whole", 0, &dest);

    var batch = try RecvBatch.init(std.testing.allocator, 4, 64);
    defer batch.deinit();

    _ = try batch.recv(receiver);

    try std.testing.expectEqualStrings("whole", batch.get(0).data);
}

test "zix udp datagram: gso, sendSegments splits a group into wire datagrams" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    const receiver = try socket.open("127.0.0.1", 0, false);
    defer socket.close(receiver);

    const sender = try socket.open("127.0.0.1", 0, false);
    defer socket.close(sender);

    if (!probe(sender)) return error.SkipZigTest;

    const dest = try address.parseBind("127.0.0.1", try testBoundPort(receiver));
    try sendSegments(sender, "aaaabbbbcc", 4, &dest);

    var batch = try RecvBatch.init(std.testing.allocator, 4, 64);
    defer batch.deinit();

    const timeout: std.posix.timeval = .{
        .sec = 0,
        .usec = 100_000,
    };
    const timeout_bytes = std.mem.asBytes(&timeout);
    try std.posix.setsockopt(receiver, linux.SOL.SOCKET, linux.SO.RCVTIMEO, timeout_bytes);

    // Each segment is copied out, a later recv reuses the slots.
    var joined: [32]u8 = undefined;
    var joined_len: usize = 0;
    var count: usize = 0;
    var attempt: usize = 0;
    while (count < 3 and attempt < 20) : (attempt += 1) {
        const got = try batch.recv(receiver);
        for (0..got) |index| {
            const data = batch.get(index).data;
            @memcpy(joined[joined_len..][0..data.len], data);
            joined[joined_len + data.len] = '|';
            joined_len += data.len + 1;
            count += 1;
        }
    }

    try std.testing.expectEqualStrings("aaaa|bbbb|cc|", joined[0..joined_len]);
}

