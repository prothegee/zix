//! ZIX fix Config
//!
//! ### file: src/zix/tcp/fix/Config.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Server configuration for one FIX 4.x session server, exported as
//! zix.Fix.ServerConfig.
//!
//! ### note:
//!
//! The session knobs (heartbeat, idle and handler timeouts) are copied into
//! ServeOpts for every connection at run().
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
const DispatchModel = @import("../../shared/dispatch.zig").Model;
const Logger = @import("../../logger/Logger.zig");

// --------------------------------------------------------- //
// Fields:

/// Io backend for the server. Caller owns, must outlive the server.
io: std.Io,
/// Bind address.
ip: []const u8,
/// Bind port. Must not be 0.
port: u16,
/// Our SenderCompID, written as tag 49 of every reply.
comp_id: []const u8,
/// Connection dispatch model. Required, no default. FIX serves .ASYNC, .EPOLL,
/// and .URING.
dispatch_model: DispatchModel,
/// Pending connections the kernel queues before accept().
kernel_backlog: u31 = 1024,
/// Worker count for .EPOLL and .URING. 0 means one worker per available CPU.
workers: usize = 0,
/// Stack size in bytes of each .EPOLL and .URING worker thread.
worker_stack_size_bytes: usize = 512 * 1024,
/// Steer each connection to the worker pinned to its CPU (SO_REUSEPORT CBPF).
reuseport_cbpf: bool = false,
/// Per-connection send buffer in bytes on the .URING path.
uring_send_buf_size: usize = 64 * 1024,
/// Max connections one .URING worker tracks. A connection past it is refused.
uring_max_conns_per_worker: usize = 1 << 16,
/// HeartBtInt (tag 108) echoed in the Logon reply when the peer omits it.
default_heartbeat_secs: u32 = 30,
/// Silence in milliseconds before a TestRequest, then a Logout after another
/// silent interval. 0 disables it.
heartbeat_timeout_ms: u32 = 0,
/// Silence in milliseconds before the connection is closed, when
/// heartbeat_timeout_ms is 0. 0 disables it.
conn_timeout_ms: u32 = 0,
/// Default handler deadline in milliseconds. A route timeout_ms tightens it.
/// 0 disables it.
handler_timeout_ms: u32 = 0,
/// Lifecycle and session logger. Caller owns, must outlive the server.
logger: ?*Logger = null,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testConfig() Self {
    return .{
        .io = std.testing.io,
        .ip = "127.0.0.1",
        .port = 9048,
        .comp_id = "ZIX",
        .dispatch_model = .ASYNC,
    };
}

test "zix fix: Config, keeps the caller address and comp_id" {
    const config = testConfig();

    try std.testing.expectEqualStrings("127.0.0.1", config.ip);
    try std.testing.expectEqual(@as(u16, 9048), config.port);
    try std.testing.expectEqualStrings("ZIX", config.comp_id);
}

test "zix fix: Config, keeps the caller dispatch model" {
    var config = testConfig();
    config.dispatch_model = .EPOLL;

    try std.testing.expectEqual(DispatchModel.EPOLL, config.dispatch_model);
}

test "zix fix: Config, kernel_backlog defaults to 1024" {
    try std.testing.expectEqual(@as(u31, 1024), testConfig().kernel_backlog);
}

test "zix fix: Config, workers defaults to 0" {
    try std.testing.expectEqual(@as(usize, 0), testConfig().workers);
}

test "zix fix: Config, worker_stack_size_bytes defaults to 512 KiB" {
    try std.testing.expectEqual(@as(usize, 512 * 1024), testConfig().worker_stack_size_bytes);
}

test "zix fix: Config, reuseport_cbpf defaults to false" {
    try std.testing.expect(!testConfig().reuseport_cbpf);
}

test "zix fix: Config, uring_send_buf_size defaults to 64 KiB" {
    try std.testing.expectEqual(@as(usize, 64 * 1024), testConfig().uring_send_buf_size);
}

test "zix fix: Config, uring_max_conns_per_worker defaults to 65536" {
    try std.testing.expectEqual(@as(usize, 1 << 16), testConfig().uring_max_conns_per_worker);
}

test "zix fix: Config, default_heartbeat_secs defaults to 30" {
    try std.testing.expectEqual(@as(u32, 30), testConfig().default_heartbeat_secs);
}

test "zix fix: Config, heartbeat_timeout_ms defaults to 0" {
    try std.testing.expectEqual(@as(u32, 0), testConfig().heartbeat_timeout_ms);
}

test "zix fix: Config, conn_timeout_ms defaults to 0" {
    try std.testing.expectEqual(@as(u32, 0), testConfig().conn_timeout_ms);
}

test "zix fix: Config, handler_timeout_ms defaults to 0" {
    try std.testing.expectEqual(@as(u32, 0), testConfig().handler_timeout_ms);
}

test "zix fix: Config, logger defaults to null" {
    try std.testing.expectEqual(@as(?*Logger, null), testConfig().logger);
}

