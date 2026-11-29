//! ZIX Http3 Config
//!
//! ### file: src/zix/udp/http3/Config.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Server configuration for zix.Http3: the UDP substrate knobs, the QUIC and
//! HTTP/3 knobs, TLS, logging, and the static root.
//!
//! ### note:
//!
//! allocator must be general-purpose, not an arena. tls is required at run:
//! QUIC has no cleartext mode.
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
const tlz = @import("tlz");
const DispatchModel = @import("../../shared/dispatch.zig").Model;
const Logger = @import("../../logger/Logger.zig");
const reassembly = @import("h3/reassembly/reassembly.zig");

// --------------------------------------------------------- //
// Fields:

/// Io backend for the server. Caller owns, must outlive the server.
io: std.Io,
/// Backing allocator. Must be general-purpose (e.g. std.heap.smp_allocator).
allocator: std.mem.Allocator,
/// Bind address.
ip: []const u8,
/// Bind port. Must not be 0.
port: u16,
/// Dispatch model. Required, no default. .ASYNC runs one worker with CID demux,
/// .EPOLL and .URING one SO_REUSEPORT worker per core (Linux only).
dispatch_model: DispatchModel,
/// Worker count for .EPOLL and .URING. 0 means one per available CPU.
workers: usize = 0,
/// Stack size in bytes of each .EPOLL and .URING worker thread.
worker_stack_size_bytes: usize = 512 * 1024,
/// SO_BUSY_POLL spin window in microseconds per socket (.EPOLL, .URING). 0
/// leaves it unset.
busy_poll_us: u32 = 0,
/// SO_ATTACH_REUSEPORT_CBPF steering by receiving CPU (.EPOLL, .URING). Keep it
/// false for QUIC: per-packet steering breaks flow affinity.
reuseport_cbpf: bool = false,
/// Datagrams received per recvmmsg call.
recv_batch: usize = 32,
/// Packets coalesced per sendmmsg flush.
send_batch: usize = 32,
/// Receive buffer per datagram in bytes. 1500 is the common Ethernet MTU.
max_recv_buf: usize = 1500,
/// Requested SO_RCVBUF per socket in bytes, capped at net.core.rmem_max. 0
/// keeps the kernel default.
socket_rcvbuf: usize = 4 * 1024 * 1024,
/// Requested SO_SNDBUF per socket in bytes, capped at net.core.wmem_max. 0
/// keeps the kernel default.
socket_sndbuf: usize = 4 * 1024 * 1024,
/// Coalesce a multi-packet flight to one peer with UDP GSO (UDP_SEGMENT).
/// Probed at worker start, sendmmsg before Linux 4.18.
gso_enabled: bool = true,
/// Server-issued connection ID length in bytes (RFC 9000 5.1).
cid_len: u8 = 8,
/// Idle timeout in milliseconds (RFC 9000 10.1).
max_idle_ms: u32 = 30000,
/// Maximum concurrent request streams (RFC 9000 4.6).
max_streams: u32 = 128,
/// Target 1-RTT datagram size in bytes. Effective is the minimum of this, the
/// client's max_udp_payload_size, and 16 KiB. 1200 is the QUIC minimum.
max_datagram_size: u64 = 1200,
/// Cap on STREAM payload bytes per 1-RTT packet. 0 derives it from the
/// datagram size.
max_stream_chunk: usize = 0,
/// Response packets kept in flight before waiting for ACKs: the congestion
/// window ceiling (RFC 9002) and the loss ring depth.
max_inflight_packets: usize = 128,
/// Initial congestion window in packets (RFC 9002 7.2 suggests 10).
initial_window_packets: usize = 32,
/// Request streams one worker assembles at once. 0 holds nothing, a request
/// split across packets is answered 503. Cost: workers * this *
/// max_request_stream_bytes * 9 / 8.
max_pending_request_streams: usize = reassembly.DEFAULT_PENDING_STREAMS,
/// Bytes one assembled request stream holds: HEADERS plus body. A body past it
/// is delivered cut and reported short. Raised to 1024 when smaller.
max_request_stream_bytes: usize = reassembly.DEFAULT_STREAM_BYTES,
/// TLS 1.3 context (cert, key, ALPN). Caller owns, must outlive the server.
/// Null is rejected at run: QUIC has no cleartext mode.
tls: ?*tlz.Context = null,
/// Lifecycle and access logger. Caller owns, must outlive the server.
logger: ?*Logger = null,
/// Handler deadline in milliseconds, seeded onto Context.deadline_ns. 0 means
/// no deadline.
handler_timeout_ms: u32 = 0,
/// Static root. Empty turns it off. A request matching no route is served as a
/// file before 404, ".." is rejected, Range is not served. Checked at run.
public_dir: []const u8 = "",
/// Static cache window in milliseconds. 0 turns static serving off on this
/// engine: a body outlives the handler, so it must come from the cache.
public_dir_cache_ttl_ms: u32 = 0,
/// Static cache slot count, rounded down to a power of two. One slot holds a
/// file and its .br and .gz siblings.
public_dir_cache_max_entries: u32 = 256,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testConfig() Self {
    return .{
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        .ip = "127.0.0.1",
        .port = 9063,
        .dispatch_model = .ASYNC,
    };
}

test "zix http3: Config, keeps the caller address and model" {
    const config = testConfig();

    try std.testing.expectEqualStrings("127.0.0.1", config.ip);
    try std.testing.expectEqual(@as(u16, 9063), config.port);
    try std.testing.expectEqual(DispatchModel.ASYNC, config.dispatch_model);
}

test "zix http3: Config, the UDP knobs keep their defaults" {
    const config = testConfig();

    try std.testing.expectEqual(@as(usize, 0), config.workers);
    try std.testing.expectEqual(@as(usize, 512 * 1024), config.worker_stack_size_bytes);
    try std.testing.expectEqual(@as(u32, 0), config.busy_poll_us);
    try std.testing.expect(!config.reuseport_cbpf);
    try std.testing.expectEqual(@as(usize, 32), config.recv_batch);
    try std.testing.expectEqual(@as(usize, 32), config.send_batch);
    try std.testing.expectEqual(@as(usize, 1500), config.max_recv_buf);
    try std.testing.expectEqual(@as(usize, 4 * 1024 * 1024), config.socket_rcvbuf);
    try std.testing.expectEqual(@as(usize, 4 * 1024 * 1024), config.socket_sndbuf);
    try std.testing.expect(config.gso_enabled);
}

test "zix http3: Config, the QUIC knobs keep their defaults" {
    const config = testConfig();

    try std.testing.expectEqual(@as(u8, 8), config.cid_len);
    try std.testing.expectEqual(@as(u32, 30000), config.max_idle_ms);
    try std.testing.expectEqual(@as(u32, 128), config.max_streams);
    try std.testing.expectEqual(@as(u64, 1200), config.max_datagram_size);
    try std.testing.expectEqual(@as(usize, 0), config.max_stream_chunk);
    try std.testing.expectEqual(@as(usize, 128), config.max_inflight_packets);
    try std.testing.expectEqual(@as(usize, 32), config.initial_window_packets);
}

test "zix http3: Config, the request stream knobs follow reassembly" {
    const config = testConfig();

    try std.testing.expectEqual(@as(usize, 16), config.max_pending_request_streams);
    try std.testing.expectEqual(@as(usize, 8192), config.max_request_stream_bytes);
}

test "zix http3: Config, TLS, logger, and static default to off" {
    const config = testConfig();

    try std.testing.expect(config.tls == null);
    try std.testing.expect(config.logger == null);
    try std.testing.expectEqual(@as(u32, 0), config.handler_timeout_ms);
    try std.testing.expectEqual(@as(usize, 0), config.public_dir.len);
    try std.testing.expectEqual(@as(u32, 0), config.public_dir_cache_ttl_ms);
    try std.testing.expectEqual(@as(u32, 256), config.public_dir_cache_max_entries);
}

test "zix http3: Config, a raised request stream ceiling reaches the pool" {
    var config = testConfig();
    config.max_pending_request_streams = 2;
    config.max_request_stream_bytes = 64 * 1024;

    var pool = try reassembly.Pool.init(
        config.allocator,
        config.max_pending_request_streams,
        config.max_request_stream_bytes,
    );
    defer pool.deinit(config.allocator);

    try std.testing.expectEqual(@as(usize, 2), pool.slots.len);
    try std.testing.expectEqual(@as(usize, 64 * 1024), pool.slots[0].buf.len);
}

test "zix http3: Config, zero pending streams gives an empty pool" {
    var config = testConfig();
    config.max_pending_request_streams = 0;

    var pool = try reassembly.Pool.init(
        config.allocator,
        config.max_pending_request_streams,
        config.max_request_stream_bytes,
    );
    defer pool.deinit(config.allocator);

    try std.testing.expectEqual(@as(usize, 0), pool.slots.len);
}

