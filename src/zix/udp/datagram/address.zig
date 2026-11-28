//! ZIX Udp datagram address
//!
//! ### file: src/zix/udp/datagram/address.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Converts between std.Io.net.IpAddress and the dual-stack sockaddr_in6 the
//! raw UDP syscalls read and write.
//!
//! ### note:
//!
//! An IPv4 address is kept in its IPv4-mapped form (::ffff:a.b.c.d), so one
//! AF_INET6 socket with IPV6_V6ONLY off serves both families. The port in a
//! sockaddr_in6 is big-endian.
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

// --------------------------------------------------------- //
// Private:

/// The IPv4-mapped IPv6 prefix (::ffff:0:0/96), the first 12 address bytes.
const V4_MAPPED_PREFIX = [_]u8{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff };

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The text is not an IPv4 or IPv6 address
    ZixUdp_Address_ParseFailed,
};

/// Byte length of one sockaddr_in6, the name length of a raw UDP message.
pub const SOCKADDR_IN6_LEN: std.posix.socklen_t = @sizeOf(std.posix.sockaddr.in6);

/// Build a dual-stack sockaddr_in6 from a parsed address.
///
/// Param:
/// ip - std.Io.net.IpAddress (IPv4 or IPv6 address with a port)
///
/// Return:
/// - std.posix.sockaddr.in6 (IPv4 as IPv4-mapped, port big-endian)
pub fn ipToSockaddr6(ip: std.Io.net.IpAddress) std.posix.sockaddr.in6 {
    var addr: [16]u8 = @splat(0);
    var port: u16 = undefined;

    switch (ip) {
        .ip4 => |ip4| {
            @memcpy(addr[0..12], &V4_MAPPED_PREFIX);
            @memcpy(addr[12..16], &ip4.bytes);
            port = ip4.port;
        },
        .ip6 => |ip6| {
            @memcpy(&addr, &ip6.bytes);
            port = ip6.port;
        },
    }

    return .{
        .port = std.mem.nativeToBig(u16, port),
        .flowinfo = 0,
        .addr = addr,
        .scope_id = 0,
    };
}

/// Recover a std.Io.net.IpAddress from a sockaddr_in6 the kernel filled in.
///
/// Param:
/// sockaddr - std.posix.sockaddr.in6 (kernel address, port big-endian)
///
/// Return:
/// - std.Io.net.IpAddress (IPv4 for an IPv4-mapped address, else IPv6)
pub fn sockaddr6ToIp(sockaddr: std.posix.sockaddr.in6) std.Io.net.IpAddress {
    const port = std.mem.bigToNative(u16, sockaddr.port);

    if (std.mem.eql(u8, sockaddr.addr[0..12], &V4_MAPPED_PREFIX)) {
        return .{
            .ip4 = .{
                .bytes = sockaddr.addr[12..16].*,
                .port = port,
            },
        };
    }

    return .{
        .ip6 = .{
            .bytes = sockaddr.addr,
            .port = port,
        },
    };
}

/// Parse a bind address ("::", "0.0.0.0", "127.0.0.1") into a sockaddr_in6.
///
/// Param:
/// ip - []const u8 (IPv4 or IPv6 text)
/// port - u16 (bind port)
///
/// Return:
/// - std.posix.sockaddr.in6
/// - Error.ZixUdp_Address_ParseFailed when ip is not an address
pub fn parseBind(ip: []const u8, port: u16) Error!std.posix.sockaddr.in6 {
    const parsed = std.Io.net.IpAddress.parse(ip, port) catch |err| switch (err) {
        else => return Error.ZixUdp_Address_ParseFailed,
    };

    return ipToSockaddr6(parsed);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix udp datagram: address, an IPv4 address maps behind the ::ffff: prefix" {
    const sockaddr = ipToSockaddr6(try std.Io.net.IpAddress.parse("127.0.0.1", 9070));

    try std.testing.expectEqualSlices(u8, &V4_MAPPED_PREFIX, sockaddr.addr[0..12]);
    try std.testing.expectEqualSlices(u8, &.{ 127, 0, 0, 1 }, sockaddr.addr[12..16]);
}

test "zix udp datagram: address, the port is stored big-endian" {
    const sockaddr = ipToSockaddr6(try std.Io.net.IpAddress.parse("127.0.0.1", 9070));

    try std.testing.expectEqual(std.mem.nativeToBig(u16, 9070), sockaddr.port);
}

test "zix udp datagram: address, an IPv4 address round-trips as IPv4" {
    const sockaddr = ipToSockaddr6(try std.Io.net.IpAddress.parse("127.0.0.1", 9070));
    const back = sockaddr6ToIp(sockaddr);

    try std.testing.expectEqual(@as(u16, 9070), back.ip4.port);
    try std.testing.expectEqualSlices(u8, &.{ 127, 0, 0, 1 }, &back.ip4.bytes);
}

test "zix udp datagram: address, a native IPv6 address round-trips as IPv6" {
    const back = sockaddr6ToIp(ipToSockaddr6(try std.Io.net.IpAddress.parse("::1", 9071)));
    var loopback: [16]u8 = @splat(0);
    loopback[15] = 1;

    try std.testing.expectEqual(@as(u16, 9071), back.ip6.port);
    try std.testing.expectEqualSlices(u8, &loopback, &back.ip6.bytes);
}

test "zix udp datagram: address, flowinfo and scope_id are zero" {
    const sockaddr = ipToSockaddr6(try std.Io.net.IpAddress.parse("::1", 9071));

    try std.testing.expectEqual(@as(u32, 0), sockaddr.flowinfo);
    try std.testing.expectEqual(@as(u32, 0), sockaddr.scope_id);
}

test "zix udp datagram: address, parseBind accepts a dotted quad" {
    const sockaddr = try parseBind("10.0.0.1", 53);

    try std.testing.expectEqualSlices(u8, &.{ 10, 0, 0, 1 }, sockaddr.addr[12..16]);
}

test "zix udp datagram: address, parseBind maps :: to all zero bytes" {
    const sockaddr = try parseBind("::", 53);
    const zeros: [16]u8 = @splat(0);

    try std.testing.expectEqualSlices(u8, &zeros, &sockaddr.addr);
}

test "zix udp datagram: address, parseBind keeps a zero port" {
    const sockaddr = try parseBind("127.0.0.1", 0);

    try std.testing.expectEqual(@as(u16, 0), sockaddr.port);
}

test "zix udp datagram: address, parseBind of a host name is ParseFailed" {
    try std.testing.expectError(Error.ZixUdp_Address_ParseFailed, parseBind("localhost", 53));
}

test "zix udp datagram: address, parseBind of empty text is ParseFailed" {
    try std.testing.expectError(Error.ZixUdp_Address_ParseFailed, parseBind("", 53));
}

test "zix udp datagram: address, SOCKADDR_IN6_LEN is 28 bytes" {
    try std.testing.expectEqual(@as(std.posix.socklen_t, 28), SOCKADDR_IN6_LEN);
}

