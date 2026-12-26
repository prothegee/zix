//! ZIX Http2 Grpc Config
//!
//! ### file: src/zix/tcp/http2/grpc/Config.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Server configuration for one gRPC (h2c) instance.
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
const tlz = @import("tlz");
const DispatchModel = @import("../../../shared/dispatch.zig").Model;
const Logger = @import("../../../logger/Logger.zig");
const ServeOpts = @import("ServeOpts.zig");

// --------------------------------------------------------- //
// Fields:

/// Caller-provided io backend. Must outlive the server.
io: std.Io,
ip: []const u8,
/// Must be non-zero.
port: u16,
/// .ASYNC is the portable model: fixed workers, idle connections parked in
/// epoll or kqueue. .EPOLL and .URING are the Linux multiplexed loops,
/// rejected off Linux.
dispatch_model: DispatchModel,
kernel_backlog: u31 = 1024,
/// Worker threads. 0 means one per CPU. Under .ASYNC an idle connection holds no
/// worker, but a running handler holds one until it returns, and a
/// server-streaming call until it ends.
workers: usize = 0,
/// Worker thread stack in bytes for .EPOLL, .URING, and the TLS handler
/// threads. Demand-paged, so RSS only grows with the depth a handler uses.
/// Thread-local storage takes about 320 KiB of it, and serving TLS needs more
/// than 512 KiB in total: a smaller stack overflows and ends the process.
worker_stack_size_bytes: usize = 1 * 1024 * 1024,
/// SO_BUSY_POLL spin window in microseconds (.EPOLL and .URING). 0 leaves it unset.
busy_poll_us: u32 = 0,
/// Steer a new connection to the listener on the CPU that received it
/// (.EPOLL and .URING). Opt-in.
reuseport_cbpf: bool = false,
/// Per-connection receive buffer floor in bytes (.EPOLL and .URING). The
/// reader is sized to the larger of this and one max frame.
max_recv_buf: usize = 64 * 1024,
/// Initial size in bytes of the per-connection TLS pending-write buffer. It
/// grows on demand.
tls_write_buf_initial_bytes: usize = 16 * 1024,
/// Advertised as SETTINGS_MAX_CONCURRENT_STREAMS.
max_streams: u32 = 128,
/// Advertised as SETTINGS_MAX_FRAME_SIZE, in bytes.
max_frame_size: u32 = 16384,
/// HPACK scratch buffer size per connection, in bytes.
max_header_scratch: usize = 4096,
/// Largest gRPC body buffered per stream, in bytes.
max_body: usize = 16384,
/// Global handler budget in milliseconds. 0 disables it. At dispatch the
/// deadline is the tightest of this, Route.timeout_ms, and grpc-timeout.
handler_timeout_ms: u32 = 0,
/// Gzip the DATA frames for a client that sends grpc-accept-encoding: gzip.
compress: bool = false,
/// Enable the per-worker unary response cache.
response_cache: bool = false,
/// Response cache slot count, rounded down to a power of two.
cache_max_entries: u32 = 256,
/// A response message larger than this many bytes bypasses the cache.
cache_max_value_bytes: u32 = 16 * 1024,
/// Default cache freshness in milliseconds.
cache_ttl_ms: u32 = 1000,
/// Ceiling on per-worker cache memory in bytes. 0 disables the ceiling.
cache_max_total_bytes: usize = 0,
/// gRPC over TLS, opt in. When set, the server serves gRPC over TLS (zix.tlz),
/// ALPN h2 required. The context carries the cert, key, ALPN, and policy.
/// Caller owns, must outlive.
tls: ?*tlz.Context = null,
/// Companion TLS port for the dual listener. 0 keeps one listener (with tls
/// set, TLS only on port). Non-zero serves cleartext gRPC on port and gRPC over
/// TLS on tls_port. Ignored when tls is null.
tls_port: u16 = 0,
/// Lifecycle lines go to logger.system, one logger.rpc line per stream.
/// Caller owns it. Must outlive the server.
logger: ?*Logger = null,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// The per-connection serve knobs this config asks for.
///
/// Note:
/// - io is the pool that runs server-streaming calls.
pub fn serveOpts(self: Self) ServeOpts {
    return .{
        .max_streams = self.max_streams,
        .max_frame_size = self.max_frame_size,
        .max_header_scratch = self.max_header_scratch,
        .max_body = self.max_body,
        .conn_read_buf_min = self.max_recv_buf,
        .tls_write_buf_initial = self.tls_write_buf_initial_bytes,
        .logger = self.logger,
        .handler_timeout_ms = self.handler_timeout_ms,
        .io = self.io,
        .compress = self.compress,
        .response_cache = self.response_cache,
        .cache_max_entries = self.cache_max_entries,
        .cache_max_value_bytes = self.cache_max_value_bytes,
        .cache_ttl_ms = self.cache_ttl_ms,
        .cache_max_total_bytes = self.cache_max_total_bytes,
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testConfig() Self {
    return .{
        .io = std.testing.io,
        .ip = "127.0.0.1",
        .port = 8083,
        .dispatch_model = .ASYNC,
    };
}

test "zix http2 grpc: Config, keeps the required fields" {
    const config = testConfig();

    try std.testing.expectEqualStrings("127.0.0.1", config.ip);
    try std.testing.expectEqual(@as(u16, 8083), config.port);
    try std.testing.expectEqual(DispatchModel.ASYNC, config.dispatch_model);
}

test "zix http2 grpc: Config, keeps an explicit dispatch model" {
    const config: Self = .{
        .io = std.testing.io,
        .ip = "0.0.0.0",
        .port = 1,
        .dispatch_model = .URING,
        .workers = 4,
    };

    try std.testing.expectEqual(DispatchModel.URING, config.dispatch_model);
    try std.testing.expectEqual(@as(usize, 4), config.workers);
}

test "zix http2 grpc: Config, worker defaults" {
    const config = testConfig();

    try std.testing.expectEqual(@as(usize, 0), config.workers);
    try std.testing.expectEqual(@as(u31, 1024), config.kernel_backlog);
    try std.testing.expectEqual(@as(usize, 1024 * 1024), config.worker_stack_size_bytes);
    try std.testing.expectEqual(@as(u32, 0), config.busy_poll_us);
    try std.testing.expect(!config.reuseport_cbpf);
}

test "zix http2 grpc: Config, buffer defaults" {
    const config = testConfig();

    try std.testing.expectEqual(@as(usize, 64 * 1024), config.max_recv_buf);
    try std.testing.expectEqual(@as(usize, 16 * 1024), config.tls_write_buf_initial_bytes);
    try std.testing.expectEqual(@as(usize, 4096), config.max_header_scratch);
}

test "zix http2 grpc: Config, stream and frame defaults" {
    const config = testConfig();

    try std.testing.expectEqual(@as(u32, 128), config.max_streams);
    try std.testing.expectEqual(@as(u32, 16384), config.max_frame_size);
    try std.testing.expectEqual(@as(usize, 16384), config.max_body);
}

test "zix http2 grpc: Config, handler_timeout_ms defaults to zero" {
    const config = testConfig();

    try std.testing.expectEqual(@as(u32, 0), config.handler_timeout_ms);
}

test "zix http2 grpc: Config, compress defaults off" {
    const config = testConfig();

    try std.testing.expect(!config.compress);
}

test "zix http2 grpc: Config, response cache defaults off" {
    const config = testConfig();

    try std.testing.expect(!config.response_cache);
    try std.testing.expectEqual(@as(u32, 256), config.cache_max_entries);
    try std.testing.expectEqual(@as(u32, 16 * 1024), config.cache_max_value_bytes);
    try std.testing.expectEqual(@as(u32, 1000), config.cache_ttl_ms);
    try std.testing.expectEqual(@as(usize, 0), config.cache_max_total_bytes);
}

test "zix http2 grpc: Config, logger defaults to null" {
    const config = testConfig();

    try std.testing.expectEqual(@as(?*Logger, null), config.logger);
}

test "zix http2 grpc: Config, keeps the largest port" {
    var config = testConfig();
    config.port = std.math.maxInt(u16);

    try std.testing.expectEqual(@as(u16, 65535), config.port);
}

test "zix http2 grpc: Config, keeps the largest kernel backlog" {
    var config = testConfig();
    config.kernel_backlog = std.math.maxInt(u31);

    try std.testing.expectEqual(@as(u31, std.math.maxInt(u31)), config.kernel_backlog);
}

test "zix http2 grpc: Config, serveOpts carries the stream and frame knobs" {
    var config = testConfig();
    config.max_streams = 7;
    config.max_frame_size = 32768;
    config.max_header_scratch = 2048;
    config.max_body = 1024;

    const opts = config.serveOpts();

    try std.testing.expectEqual(@as(usize, 7), opts.max_streams);
    try std.testing.expectEqual(@as(u32, 32768), opts.max_frame_size);
    try std.testing.expectEqual(@as(usize, 2048), opts.max_header_scratch);
    try std.testing.expectEqual(@as(usize, 1024), opts.max_body);
}

test "zix http2 grpc: Config, serveOpts maps the buffer knobs" {
    var config = testConfig();
    config.max_recv_buf = 128 * 1024;
    config.tls_write_buf_initial_bytes = 4096;

    const opts = config.serveOpts();

    try std.testing.expectEqual(@as(usize, 128 * 1024), opts.conn_read_buf_min);
    try std.testing.expectEqual(@as(usize, 4096), opts.tls_write_buf_initial);
}

test "zix http2 grpc: Config, serveOpts carries the handler knobs" {
    var config = testConfig();
    config.handler_timeout_ms = 250;
    config.compress = true;

    const opts = config.serveOpts();

    try std.testing.expectEqual(@as(u32, 250), opts.handler_timeout_ms);
    try std.testing.expect(opts.compress);
    try std.testing.expect(opts.io != null);
    try std.testing.expect(opts.logger == null);
}

test "zix http2 grpc: Config, serveOpts carries the cache knobs" {
    var config = testConfig();
    config.response_cache = true;
    config.cache_max_entries = 64;
    config.cache_max_value_bytes = 512;
    config.cache_ttl_ms = 30;
    config.cache_max_total_bytes = 8192;

    const opts = config.serveOpts();

    try std.testing.expect(opts.response_cache);
    try std.testing.expectEqual(@as(u32, 64), opts.cache_max_entries);
    try std.testing.expectEqual(@as(u32, 512), opts.cache_max_value_bytes);
    try std.testing.expectEqual(@as(u32, 30), opts.cache_ttl_ms);
    try std.testing.expectEqual(@as(usize, 8192), opts.cache_max_total_bytes);
}

test "zix http2 grpc: Config, TLS is off by default" {
    const config = testConfig();

    try std.testing.expect(config.tls == null);
    try std.testing.expectEqual(@as(u16, 0), config.tls_port);
}

test "zix http2 grpc: Config, keeps a TLS context and port" {
    var ctx: tlz.Context = undefined;
    var config = testConfig();
    config.tls = &ctx;
    config.tls_port = 9443;

    try std.testing.expect(config.tls.? == &ctx);
    try std.testing.expectEqual(@as(u16, 9443), config.tls_port);
}

