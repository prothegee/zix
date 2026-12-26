//! ZIX Http3 dispatch WorkerState
//!
//! ### file: src/zix/udp/http3/dispatch/WorkerState.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The state one worker owns in every dispatch model: its connection table and
//! its request reassembly pool.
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
const ReplyPool = @import("../quic/ReplyPool.zig");
const reassembly = @import("../h3/reassembly/reassembly.zig");
const serve = @import("../serve/serve.zig");

// --------------------------------------------------------- //
// Fields:

/// The worker's connections, heap allocated (a ConnTable is large).
table: *serve.ConnTable,
/// The worker's request reassembly pool.
pool: reassembly.Pool,
/// The worker's held copies of unacknowledged coalesced packets.
replies: ReplyPool,

const Self = @This();

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The table or a pool could not be allocated
    ZixHttp3_WorkerState_OutOfMemory,
};

/// Allocate the table and open the pools from the config.
///
/// Param:
/// config - Config (allocator and pool knobs)
///
/// Return:
/// - Self
/// - Error.ZixHttp3_WorkerState_OutOfMemory
pub fn open(config: Config) Error!Self {
    const table = config.allocator.create(serve.ConnTable) catch |err| switch (err) {
        error.OutOfMemory => return Error.ZixHttp3_WorkerState_OutOfMemory,
    };
    errdefer config.allocator.destroy(table);
    table.* = .{};

    var pool = serve.openReassemblyPool(config) catch |err| switch (err) {
        error.ZixHttp3_Serve_OutOfMemory => return Error.ZixHttp3_WorkerState_OutOfMemory,
    };

    errdefer pool.deinit(config.allocator);

    const replies = serve.openReplyPool(config) catch |err| switch (err) {
        error.ZixHttp3_Serve_OutOfMemory => return Error.ZixHttp3_WorkerState_OutOfMemory,
    };

    return .{
        .table = table,
        .pool = pool,
        .replies = replies,
    };
}

/// Hand back every static pin still held, then free the pools and the table.
///
/// Param:
/// config - Config (the allocator open used)
///
/// Return:
/// - void
pub fn close(self: *Self, config: Config) void {
    for (0..serve.ConnTable.SLOT_CAPACITY) |slot| {
        const conn = self.table.at(slot) orelse continue;
        conn.releaseAllStaticPins();
    }
    self.pool.deinit(config.allocator);
    self.replies.deinit(config.allocator);
    config.allocator.destroy(self.table);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testConfig() Config {
    return .{
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        .ip = "127.0.0.1",
        .port = 9063,
        .dispatch_model = .ASYNC,
    };
}

test "zix http3 dispatch: WorkerState, open starts with an empty table" {
    const config = testConfig();
    var state = try Self.open(config);
    defer state.close(config);

    try std.testing.expectEqual(@as(usize, 0), state.table.count);
}

test "zix http3 dispatch: WorkerState, open sizes the pool from the config" {
    var config = testConfig();
    config.max_pending_request_streams = 3;
    var state = try Self.open(config);
    defer state.close(config);

    try std.testing.expectEqual(@as(usize, 3), state.pool.slots.len);
}

test "zix http3 dispatch: WorkerState, a failed table allocation is OutOfMemory" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{
        .fail_index = 0,
    });
    var config = testConfig();
    config.allocator = failing.allocator();

    try std.testing.expectError(Error.ZixHttp3_WorkerState_OutOfMemory, Self.open(config));
}

test "zix http3 dispatch: WorkerState, a failed reply pool frees everything before it" {
    var config = testConfig();
    config.max_pending_request_streams = 0;
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{
        .fail_index = 1,
    });
    config.allocator = failing.allocator();

    try std.testing.expectError(Error.ZixHttp3_WorkerState_OutOfMemory, Self.open(config));
}

test "zix http3 dispatch: WorkerState, a failed pool allocation frees the table" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{
        .fail_index = 1,
    });
    var config = testConfig();
    config.allocator = failing.allocator();

    try std.testing.expectError(Error.ZixHttp3_WorkerState_OutOfMemory, Self.open(config));
}

