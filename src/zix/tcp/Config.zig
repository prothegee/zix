//! ZIX Tcp Config
//!
//! ### file: src/zix/tcp/Config.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Server configuration for one raw TCP stream server.
//!
//! ### note:
//!
//! reuseport_cbpf is kept for caller compatibility only. No dispatch model
//! reads it, so setting it changes nothing.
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
const Logger = @import("../logger/Logger.zig");

// --------------------------------------------------------- //
// Fields:

/// Io backend for the server. Caller owns, must outlive the server.
io: std.Io,
/// Bind address.
ip: []const u8,
/// Bind port. Must not be 0.
port: u16,
/// Connection dispatch model. Required, no default. TCP serves .ASYNC,
/// .EPOLL, and .URING.
dispatch_model: DispatchModel,
/// Pending connections the kernel queues before accept().
kernel_backlog: u31 = 4096,
/// Worker count for .EPOLL and .URING. 0 means one worker per CPU.
/// .ASYNC ignores it.
workers: usize = 0,
/// Stack size in bytes of each .EPOLL and .URING worker thread.
worker_stack_size_bytes: usize = 512 * 1024,
/// Reserved, no effect. Kept so existing callers still compile.
reuseport_cbpf: bool = false,
/// Max payload bytes per frame on the .URING framed path. A larger frame
/// closes the connection.
max_recv_buf: usize = 4 * 1024,
/// Per-connection send buffer in bytes on the .URING framed path.
uring_send_buf_size: usize = 64 * 1024,
/// Max connections one .URING worker tracks. A connection past it is refused.
uring_max_conns_per_worker: usize = 1 << 16,
/// Receive timeout per accepted connection in milliseconds (SO_RCVTIMEO).
/// 0 disables it.
recv_timeout_ms: u32 = 0,
/// Send timeout per accepted connection in milliseconds (SO_SNDTIMEO).
/// 0 disables it.
send_timeout_ms: u32 = 0,
/// Lifecycle and per-connection logger. Caller owns, must outlive the server.
logger: ?*Logger = null,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testConfig() Self {
    return .{
        .io = std.testing.io,
        .ip = "127.0.0.1",
        .port = 9300,
        .dispatch_model = .ASYNC,
    };
}

test "zix tcp: Config, keeps the caller address" {
    const config = testConfig();

    try std.testing.expectEqualStrings("127.0.0.1", config.ip);
    try std.testing.expectEqual(@as(u16, 9300), config.port);
}

test "zix tcp: Config, keeps the caller dispatch model" {
    const config = testConfig();

    try std.testing.expectEqual(DispatchModel.ASYNC, config.dispatch_model);
}

test "zix tcp: Config, kernel_backlog defaults to 4096" {
    const config = testConfig();

    try std.testing.expectEqual(@as(u31, 4096), config.kernel_backlog);
}

test "zix tcp: Config, workers defaults to 0" {
    const config = testConfig();

    try std.testing.expectEqual(@as(usize, 0), config.workers);
}

test "zix tcp: Config, worker_stack_size_bytes defaults to 512 KiB" {
    const config = testConfig();

    try std.testing.expectEqual(@as(usize, 512 * 1024), config.worker_stack_size_bytes);
}

test "zix tcp: Config, reuseport_cbpf defaults to false" {
    const config = testConfig();

    try std.testing.expect(!config.reuseport_cbpf);
}

test "zix tcp: Config, max_recv_buf defaults to 4 KiB" {
    const config = testConfig();

    try std.testing.expectEqual(@as(usize, 4 * 1024), config.max_recv_buf);
}

test "zix tcp: Config, uring_send_buf_size defaults to 64 KiB" {
    const config = testConfig();

    try std.testing.expectEqual(@as(usize, 64 * 1024), config.uring_send_buf_size);
}

test "zix tcp: Config, uring_max_conns_per_worker defaults to 65536" {
    const config = testConfig();

    try std.testing.expectEqual(@as(usize, 1 << 16), config.uring_max_conns_per_worker);
}

test "zix tcp: Config, timeouts default to disabled" {
    const config = testConfig();

    try std.testing.expectEqual(@as(u32, 0), config.recv_timeout_ms);
    try std.testing.expectEqual(@as(u32, 0), config.send_timeout_ms);
}

test "zix tcp: Config, logger defaults to null" {
    const config = testConfig();

    try std.testing.expectEqual(@as(?*Logger, null), config.logger);
}

test "zix tcp: Config, keeps explicit overrides" {
    const config: Self = .{
        .io = std.testing.io,
        .ip = "0.0.0.0",
        .port = 9043,
        .dispatch_model = .URING,
        .kernel_backlog = 16,
        .workers = 4,
        .worker_stack_size_bytes = 1024 * 1024,
        .reuseport_cbpf = true,
        .max_recv_buf = 64 * 1024,
        .uring_send_buf_size = 128 * 1024,
        .uring_max_conns_per_worker = 1024,
        .recv_timeout_ms = 250,
        .send_timeout_ms = 500,
    };

    try std.testing.expectEqual(DispatchModel.URING, config.dispatch_model);
    try std.testing.expectEqual(@as(u31, 16), config.kernel_backlog);
    try std.testing.expectEqual(@as(usize, 4), config.workers);
    try std.testing.expectEqual(@as(usize, 1024 * 1024), config.worker_stack_size_bytes);
    try std.testing.expect(config.reuseport_cbpf);
    try std.testing.expectEqual(@as(usize, 64 * 1024), config.max_recv_buf);
    try std.testing.expectEqual(@as(usize, 128 * 1024), config.uring_send_buf_size);
    try std.testing.expectEqual(@as(usize, 1024), config.uring_max_conns_per_worker);
    try std.testing.expectEqual(@as(u32, 250), config.recv_timeout_ms);
    try std.testing.expectEqual(@as(u32, 500), config.send_timeout_ms);
}

test "zix tcp: Config, accepts a zero port" {
    var config = testConfig();
    config.port = 0;

    try std.testing.expectEqual(@as(u16, 0), config.port);
}

test "zix tcp: Config, kernel_backlog accepts the u31 max" {
    var config = testConfig();
    config.kernel_backlog = std.math.maxInt(u31);

    try std.testing.expectEqual(@as(u31, std.math.maxInt(u31)), config.kernel_backlog);
}

test "zix tcp: Config, timeouts accept the u32 max" {
    var config = testConfig();
    config.recv_timeout_ms = std.math.maxInt(u32);
    config.send_timeout_ms = std.math.maxInt(u32);

    try std.testing.expectEqual(@as(u32, std.math.maxInt(u32)), config.recv_timeout_ms);
    try std.testing.expectEqual(@as(u32, std.math.maxInt(u32)), config.send_timeout_ms);
}

