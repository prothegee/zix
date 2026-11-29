//! ZIX Http3 dispatch WorkerCtx
//!
//! ### file: src/zix/udp/http3/dispatch/WorkerCtx.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What one SO_REUSEPORT worker of a group gets: the config, its bound socket,
//! its index, and the stop and failure flags the group shares.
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
const Config = @import("../Config.zig");

// --------------------------------------------------------- //
// Fields:

/// Server configuration, shared read-only by the group.
config: Config,
/// The worker's bound UDP socket. The worker closes it.
fd: std.posix.socket_t,
/// Index of the worker, also its CPU pin.
worker_id: usize,
/// Set to stop every worker of the group.
stop: *std.atomic.Value(bool),
/// Set when a worker failed to set up or run.
failed: *std.atomic.Value(bool),

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Record a setup failure and stop the group.
///
/// Return:
/// - void
pub fn failSetup(self: *const Self) void {
    self.failed.store(true, .release);
    self.stop.store(true, .release);
}

/// Whether the group was told to stop.
///
/// Return:
/// - bool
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
            .port = 9063,
            .dispatch_model = .EPOLL,
        },
        .fd = undefined,
        .worker_id = 2,
        .stop = stop,
        .failed = failed,
    };
}

test "zix http3 dispatch: WorkerCtx, failSetup sets failed" {
    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);

    testCtx(&stop, &failed).failSetup();

    try std.testing.expect(failed.load(.acquire));
}

test "zix http3 dispatch: WorkerCtx, failSetup stops the group" {
    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);

    testCtx(&stop, &failed).failSetup();

    try std.testing.expect(stop.load(.acquire));
}

test "zix http3 dispatch: WorkerCtx, stopped follows the shared flag" {
    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);
    const ctx = testCtx(&stop, &failed);

    try std.testing.expect(!ctx.stopped());

    stop.store(true, .release);

    try std.testing.expect(ctx.stopped());
}

test "zix http3 dispatch: WorkerCtx, keeps the worker index" {
    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);

    try std.testing.expectEqual(@as(usize, 2), testCtx(&stop, &failed).worker_id);
}

