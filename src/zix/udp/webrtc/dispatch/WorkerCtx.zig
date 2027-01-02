//! ZIX Webrtc dispatch WorkerCtx
//!
//! ### file: src/zix/udp/webrtc/dispatch/WorkerCtx.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Setup of one .EPOLL or .URING worker: its socket, its index, and the stop and failed flags
//! its group shares.
//!
//! ### note:
//!
//! Passed by value to the worker thread. The worker owns and closes fd.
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
const ServerConfig = @import("../ServerConfig.zig");

// --------------------------------------------------------- //
// Fields:

/// Server configuration of the group.
config: ServerConfig,
/// This worker's bound SO_REUSEPORT socket, closed by the worker.
fd: std.posix.socket_t,
/// Worker index, also its CPU pin slot.
worker_id: usize,
/// Shared stop flag of the group.
stop: *std.atomic.Value(bool),
/// Set by a worker whose loop could not start or run.
failed: *std.atomic.Value(bool),

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Mark the group failed and stop every worker of it.
pub fn failSetup(self: *const Self) void {
    self.failed.store(true, .release);
    self.stop.store(true, .release);
}

/// Whether the group was asked to stop.
pub fn stopped(self: *const Self) bool {
    return self.stop.load(.acquire);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testCtx(stop: *std.atomic.Value(bool), failed: *std.atomic.Value(bool)) Self {
    return .{
        .config = .{
            .io = std.testing.io,
            .allocator = std.testing.allocator,
            .ip = "127.0.0.1",
            .port = 9083,
            .dispatch_model = .EPOLL,
        },
        .fd = undefined,
        .worker_id = 2,
        .stop = stop,
        .failed = failed,
    };
}

test "zix webrtc dispatch: WorkerCtx, failSetup marks and stops the group" {
    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);

    testCtx(&stop, &failed).failSetup();

    try std.testing.expect(failed.load(.acquire));
    try std.testing.expect(stop.load(.acquire));
}

test "zix webrtc dispatch: WorkerCtx, stopped follows the shared flag" {
    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);
    const ctx = testCtx(&stop, &failed);

    try std.testing.expect(!ctx.stopped());

    stop.store(true, .release);

    try std.testing.expect(ctx.stopped());
    try std.testing.expect(!failed.load(.acquire));
}

