//! ZIX Udp Config
//!
//! ### file: src/zix/udp/Config.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Server configuration for the typed (Server) and raw (Raw) UDP servers.
//!
//! ### note:
//!
//! allocator must be general-purpose (e.g. std.heap.smp_allocator). The typed
//! server frees a broadcast snapshot per packet, an arena never frees it.
//! The typed server runs one async receive loop, so the dispatch, worker, and
//! batch fields apply to Raw only.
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
const DispatchModel = @import("../shared/dispatch.zig").Model;
const Endianness = @import("endianness.zig").Endianness;
const Logger = @import("../logger/Logger.zig");

// --------------------------------------------------------- //
// Fields:

/// Io backend for the server. Caller owns, must outlive the server.
io: std.Io,
/// Typed client list, broadcast snapshots, and the raw batches and worker
/// table. Must be general-purpose, not an arena.
allocator: std.mem.Allocator,
/// Bind address.
ip: []const u8,
/// Bind port. Must not be 0 (RFC 768).
port: u16,
/// When true, init applies the --ip and --port overrides from its args.
allow_args: bool = false,
/// Raw dispatch model. Required, no default. Raw serves .ASYNC (one worker),
/// .EPOLL and .URING (one SO_REUSEPORT worker per CPU, Linux only).
dispatch_model: DispatchModel,
/// Raw worker count for .EPOLL and .URING. 0 means one per available CPU.
workers: usize = 0,
/// Stack size in bytes of each .EPOLL and .URING worker thread.
worker_stack_size_bytes: usize = 512 * 1024,
/// SO_BUSY_POLL spin window in microseconds on each raw socket. 0 leaves it
/// unset. No effect on a kernel without SO_BUSY_POLL.
busy_poll_us: u32 = 0,
/// Steer each datagram to the .EPOLL or .URING worker of the CPU that
/// received it (SO_ATTACH_REUSEPORT_CBPF). A kernel that refuses it keeps the
/// default hash.
reuseport_cbpf: bool = false,
/// Set SO_REUSEADDR and SO_REUSEPORT on the .ASYNC raw socket, so more
/// processes can bind the same port.
reuse_address: bool = false,
/// Datagrams received per recvmmsg call on the raw path.
recv_batch: usize = 32,
/// Replies coalesced per sendmmsg flush on the raw path.
send_batch: usize = 32,
/// Raw receive buffer per datagram in bytes. 1500 is the common Ethernet MTU.
/// The typed server uses @sizeOf(Packet) instead.
max_recv_buf: usize = 1500,
/// Coalesce same-peer raw replies with UDP GSO (UDP_SEGMENT). Probed at worker
/// start, left off before Linux 4.18.
gso_enabled: bool = false,
/// Wire byte order. The typed server relays raw bytes and does not apply it,
/// it is kept to match the client.
endianness: Endianness = .LITTLE,
/// Silence in milliseconds before a typed client counts as disconnected.
conn_timeout_ms: u32 = 5000,
/// Typed receive poll interval in milliseconds, the disconnect check period.
poll_timeout_ms: i64 = 2000,
/// Send a 0x06 ACK byte back on every accepted typed packet.
auto_ack: bool = false,
/// Send a 0x15 NACK byte back on a typed datagram of the wrong size.
error_report: bool = false,
/// Echo every accepted typed packet back to its sender.
auto_echo: bool = false,
/// Relay every accepted typed packet to every connected client.
broadcast: bool = false,
/// Lifecycle and per-packet logger. Caller owns, must outlive the server.
logger: ?*Logger = null,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testConfig() Self {
    return .{
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        .ip = "127.0.0.1",
        .port = 9100,
        .dispatch_model = .ASYNC,
    };
}

test "zix udp: Config, keeps the caller address" {
    const config = testConfig();

    try std.testing.expectEqualStrings("127.0.0.1", config.ip);
    try std.testing.expectEqual(@as(u16, 9100), config.port);
}

test "zix udp: Config, keeps the caller allocator" {
    const config = testConfig();

    try std.testing.expectEqual(std.testing.allocator.ptr, config.allocator.ptr);
}

test "zix udp: Config, keeps the caller dispatch model" {
    const config = testConfig();

    try std.testing.expectEqual(DispatchModel.ASYNC, config.dispatch_model);
}

test "zix udp: Config, allow_args defaults to false" {
    try std.testing.expect(!testConfig().allow_args);
}

test "zix udp: Config, workers defaults to 0" {
    try std.testing.expectEqual(@as(usize, 0), testConfig().workers);
}

test "zix udp: Config, worker_stack_size_bytes defaults to 512 KiB" {
    try std.testing.expectEqual(@as(usize, 512 * 1024), testConfig().worker_stack_size_bytes);
}

test "zix udp: Config, busy_poll_us defaults to 0" {
    try std.testing.expectEqual(@as(u32, 0), testConfig().busy_poll_us);
}

test "zix udp: Config, reuseport_cbpf defaults to false" {
    try std.testing.expect(!testConfig().reuseport_cbpf);
}

test "zix udp: Config, reuse_address defaults to false" {
    try std.testing.expect(!testConfig().reuse_address);
}

test "zix udp: Config, recv_batch defaults to 32" {
    try std.testing.expectEqual(@as(usize, 32), testConfig().recv_batch);
}

test "zix udp: Config, send_batch defaults to 32" {
    try std.testing.expectEqual(@as(usize, 32), testConfig().send_batch);
}

test "zix udp: Config, max_recv_buf defaults to 1500" {
    try std.testing.expectEqual(@as(usize, 1500), testConfig().max_recv_buf);
}

test "zix udp: Config, gso_enabled defaults to false" {
    try std.testing.expect(!testConfig().gso_enabled);
}

test "zix udp: Config, endianness defaults to LITTLE" {
    try std.testing.expectEqual(Endianness.LITTLE, testConfig().endianness);
}

test "zix udp: Config, conn_timeout_ms defaults to 5000" {
    try std.testing.expectEqual(@as(u32, 5000), testConfig().conn_timeout_ms);
}

test "zix udp: Config, poll_timeout_ms defaults to 2000" {
    try std.testing.expectEqual(@as(i64, 2000), testConfig().poll_timeout_ms);
}

test "zix udp: Config, typed reply flags default to false" {
    const config = testConfig();

    try std.testing.expect(!config.auto_ack);
    try std.testing.expect(!config.error_report);
    try std.testing.expect(!config.auto_echo);
    try std.testing.expect(!config.broadcast);
}

test "zix udp: Config, logger defaults to null" {
    try std.testing.expectEqual(@as(?*Logger, null), testConfig().logger);
}

test "zix udp: Config, keeps explicit overrides" {
    const config: Self = .{
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        .ip = "::",
        .port = 9070,
        .allow_args = true,
        .dispatch_model = .URING,
        .workers = 4,
        .worker_stack_size_bytes = 1024 * 1024,
        .busy_poll_us = 50,
        .reuseport_cbpf = true,
        .reuse_address = true,
        .recv_batch = 64,
        .send_batch = 16,
        .max_recv_buf = 9000,
        .gso_enabled = true,
        .endianness = .BIG,
        .conn_timeout_ms = 100,
        .poll_timeout_ms = 10,
        .auto_ack = true,
        .error_report = true,
        .auto_echo = true,
        .broadcast = true,
    };

    try std.testing.expectEqualStrings("::", config.ip);
    try std.testing.expect(config.allow_args);
    try std.testing.expectEqual(DispatchModel.URING, config.dispatch_model);
    try std.testing.expectEqual(@as(usize, 4), config.workers);
    try std.testing.expectEqual(@as(usize, 1024 * 1024), config.worker_stack_size_bytes);
    try std.testing.expectEqual(@as(u32, 50), config.busy_poll_us);
    try std.testing.expect(config.reuseport_cbpf);
    try std.testing.expect(config.reuse_address);
    try std.testing.expectEqual(@as(usize, 64), config.recv_batch);
    try std.testing.expectEqual(@as(usize, 16), config.send_batch);
    try std.testing.expectEqual(@as(usize, 9000), config.max_recv_buf);
    try std.testing.expect(config.gso_enabled);
    try std.testing.expectEqual(Endianness.BIG, config.endianness);
    try std.testing.expectEqual(@as(u32, 100), config.conn_timeout_ms);
    try std.testing.expectEqual(@as(i64, 10), config.poll_timeout_ms);
    try std.testing.expect(config.auto_ack);
    try std.testing.expect(config.error_report);
    try std.testing.expect(config.auto_echo);
    try std.testing.expect(config.broadcast);
}

test "zix udp: Config, accepts a zero port" {
    var config = testConfig();
    config.port = 0;

    try std.testing.expectEqual(@as(u16, 0), config.port);
}

test "zix udp: Config, poll_timeout_ms accepts a negative value" {
    var config = testConfig();
    config.poll_timeout_ms = -1;

    try std.testing.expectEqual(@as(i64, -1), config.poll_timeout_ms);
}

test "zix udp: Config, conn_timeout_ms accepts the u32 max" {
    var config = testConfig();
    config.conn_timeout_ms = std.math.maxInt(u32);

    try std.testing.expectEqual(@as(u32, std.math.maxInt(u32)), config.conn_timeout_ms);
}

