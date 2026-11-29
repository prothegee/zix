//! ZIX Http3 Context
//!
//! ### file: src/zix/udp/http3/Context.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Per-request context of a handler: the QUIC stream ID, io, a scratch
//! allocator, an optional deadline, the static root, and the static pin handed
//! back to the engine.
//!
//! ### note:
//!
//! The deadline is advisory: a handler checks isExpired itself, nothing is
//! interrupted.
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
const clock = @import("clock.zig");

// --------------------------------------------------------- //
// Fields:

/// The QUIC request stream ID of this call. HTTP/3 has no per-request fd.
stream_id: u64,
/// Absolute wall-clock deadline in nanoseconds. Null means no deadline.
deadline_ns: ?u64 = null,
/// Io backend of the connection.
io: std.Io,
/// Per-request scratch allocator, backed by a stack buffer.
allocator: std.mem.Allocator,
/// Static root from config.public_dir. Empty turns the static fallback off.
public_dir: []const u8 = "",
/// Static cache slot behind the body, when the router served a file. The engine
/// releases it once the response is sent.
static_slot: ?u32 = null,

const Self = @This();

// --------------------------------------------------------- //
// Private:

fn deadlineIn(ms: u64) u64 {
    return clock.wallClockNs() +| ms *| std.time.ns_per_ms;
}

// --------------------------------------------------------- //
// Public:

/// Bytes of the stack buffer behind allocator.
pub const ARENA_BYTES: usize = 4096;

/// A copy with the deadline set to now + ms.
///
/// Param:
/// ms - u64 (milliseconds from now)
///
/// Return:
/// - Self (the copy)
pub fn withTimeout(self: Self, ms: u64) Self {
    var ctx = self;
    ctx.deadline_ns = deadlineIn(ms);

    return ctx;
}

/// Set the deadline to now + ms in place.
///
/// Param:
/// ms - u64 (milliseconds from now)
///
/// Return:
/// - void
pub fn setTimeout(self: *Self, ms: u64) void {
    self.deadline_ns = deadlineIn(ms);
}

/// A copy with an absolute wall-clock deadline.
///
/// Param:
/// deadline_ns - u64 (nanoseconds since the Unix epoch)
///
/// Return:
/// - Self (the copy)
pub fn withDeadline(self: Self, deadline_ns: u64) Self {
    var ctx = self;
    ctx.deadline_ns = deadline_ns;

    return ctx;
}

/// Whether the deadline has passed. False when no deadline is set.
///
/// Return:
/// - bool
pub fn isExpired(self: *const Self) bool {
    return self.timedOut();
}

/// Whether the deadline has passed. False when no deadline is set.
///
/// Note:
/// - The handler checks it itself, nothing is interrupted.
///
/// Return:
/// - bool
pub fn timedOut(self: *const Self) bool {
    const deadline = self.deadline_ns orelse return false;

    return clock.wallClockNs() >= deadline;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testContext() Self {
    return .{
        .stream_id = 0,
        .io = std.testing.io,
        .allocator = std.testing.allocator,
    };
}

test "zix http3: Context, no deadline is never expired" {
    const ctx = testContext();

    try std.testing.expect(ctx.deadline_ns == null);
    try std.testing.expect(!ctx.isExpired());
    try std.testing.expect(!ctx.timedOut());
}

test "zix http3: Context, withTimeout sets a future deadline" {
    const before = clock.wallClockNs();
    const ctx = testContext().withTimeout(60_000);

    try std.testing.expect(ctx.deadline_ns.? >= before + 60_000 * std.time.ns_per_ms);
    try std.testing.expect(!ctx.timedOut());
}

test "zix http3: Context, withTimeout leaves the original untouched" {
    const ctx = testContext();
    _ = ctx.withTimeout(1000);

    try std.testing.expect(ctx.deadline_ns == null);
}

test "zix http3: Context, setTimeout mutates the deadline in place" {
    var ctx = testContext();
    ctx.setTimeout(60_000);

    try std.testing.expect(ctx.deadline_ns != null);
    try std.testing.expect(!ctx.timedOut());
}

test "zix http3: Context, a past deadline is expired" {
    const ctx = testContext().withDeadline(1);

    try std.testing.expect(ctx.timedOut());
    try std.testing.expect(ctx.isExpired());
}

test "zix http3: Context, a huge timeout saturates instead of wrapping" {
    const ctx = testContext().withTimeout(std.math.maxInt(u64));

    try std.testing.expectEqual(@as(?u64, std.math.maxInt(u64)), ctx.deadline_ns);
    try std.testing.expect(!ctx.isExpired());
}

test "zix http3: Context, defaults to no static root and no pin" {
    const ctx = testContext();

    try std.testing.expectEqual(@as(usize, 0), ctx.public_dir.len);
    try std.testing.expect(ctx.static_slot == null);
}

test "zix http3: Context, ARENA_BYTES is 4096" {
    try std.testing.expectEqual(@as(usize, 4096), ARENA_BYTES);
}

