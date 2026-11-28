//! ZIX fix ServeOpts
//!
//! ### file: src/zix/tcp/fix/ServeOpts.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Per-connection serving knobs of serveConn and the ring processor: logger,
//! timeouts, and the optional application handler.
//!
//! ### note:
//!
//! A null handler echoes every application message back to the peer.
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
const Logger = @import("../../logger/Logger.zig");
const HandlerFn = @import("handler.zig").HandlerFn;

// --------------------------------------------------------- //
// Fields:

/// Session logger. Each answered message writes one session line.
logger: ?*Logger = null,
/// HeartBtInt (tag 108) echoed in the Logon reply when the peer omits it.
default_heartbeat_secs: u32 = 30,
/// Silence in milliseconds before a TestRequest, then a Logout after another
/// silent interval. Before Logon the silence just closes. 0 disables it.
heartbeat_timeout_ms: u32 = 0,
/// Silence in milliseconds before the connection is closed, when
/// heartbeat_timeout_ms is 0. 0 disables it.
conn_timeout_ms: u32 = 0,
/// Default handler deadline in milliseconds. 0 disables it.
handler_timeout_ms: u32 = 0,
/// Application handler, e.g. zix.Fix.Router(...).dispatch. Null echoes.
handler: ?HandlerFn = null,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix fix: ServeOpts, logger defaults to null" {
    const opts: Self = .{};

    try std.testing.expectEqual(@as(?*Logger, null), opts.logger);
}

test "zix fix: ServeOpts, default_heartbeat_secs defaults to 30" {
    const opts: Self = .{};

    try std.testing.expectEqual(@as(u32, 30), opts.default_heartbeat_secs);
}

test "zix fix: ServeOpts, timeouts default to 0" {
    const opts: Self = .{};

    try std.testing.expectEqual(@as(u32, 0), opts.heartbeat_timeout_ms);
    try std.testing.expectEqual(@as(u32, 0), opts.conn_timeout_ms);
    try std.testing.expectEqual(@as(u32, 0), opts.handler_timeout_ms);
}

test "zix fix: ServeOpts, handler defaults to null" {
    const opts: Self = .{};

    try std.testing.expectEqual(@as(?HandlerFn, null), opts.handler);
}

