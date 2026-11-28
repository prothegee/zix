//! ZIX fix Context
//!
//! ### file: src/zix/tcp/fix/Context.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Per-message context of a routed handler: session identity, io, a scratch
//! allocator, and an optional deadline.
//!
//! ### note:
//!
//! The deadline is advisory: a handler checks isExpired itself, nothing is
//! interrupted. allocator is a stack arena of ARENA_BYTES, reset per message.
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

/// SenderCompID of the peer, from its Logon (tag 49).
sender_comp_id: []const u8,
/// Our own SenderCompID, the server comp_id.
target_comp_id: []const u8,
/// Absolute wall-clock deadline in nanoseconds. Null means no deadline.
deadline_ns: ?u64 = null,
/// Io backend of the connection.
io: std.Io,
/// Per-message scratch allocator, backed by a stack buffer.
allocator: std.mem.Allocator,
/// Connection fd. Engine use only.
_fd: std.posix.fd_t,
/// Outbound MsgSeqNum of the session. Engine use only.
_seq_out: *u32,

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
/// Return:
/// - bool
pub fn timedOut(self: *const Self) bool {
    const deadline = self.deadline_ns orelse return false;

    return clock.wallClockNs() >= deadline;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const builtin = @import("builtin");

/// Placeholder fd: Windows descriptors are handles, POSIX ones are ints.
const TEST_FD: std.posix.fd_t = if (builtin.target.os.tag == .windows)
    std.os.windows.INVALID_HANDLE_VALUE
else
    -1;

fn testContext(seq: *u32) Self {
    return .{
        .sender_comp_id = "CLIENT",
        .target_comp_id = "SERVER",
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        ._fd = TEST_FD,
        ._seq_out = seq,
    };
}

test "zix fix: Context, no deadline is never expired" {
    var seq: u32 = 1;
    const ctx = testContext(&seq);

    try std.testing.expect(ctx.deadline_ns == null);
    try std.testing.expect(!ctx.isExpired());
    try std.testing.expect(!ctx.timedOut());
}

test "zix fix: Context, withTimeout sets a future deadline" {
    var seq: u32 = 1;
    const before = clock.wallClockNs();

    const ctx = testContext(&seq).withTimeout(60_000);

    try std.testing.expect(ctx.deadline_ns.? >= before + 60_000 * std.time.ns_per_ms);
    try std.testing.expect(!ctx.isExpired());
}

test "zix fix: Context, withTimeout leaves the original untouched" {
    var seq: u32 = 1;
    const ctx = testContext(&seq);

    _ = ctx.withTimeout(1000);

    try std.testing.expect(ctx.deadline_ns == null);
}

test "zix fix: Context, setTimeout mutates the deadline in place" {
    var seq: u32 = 1;
    var ctx = testContext(&seq);

    ctx.setTimeout(60_000);

    try std.testing.expect(ctx.deadline_ns != null);
    try std.testing.expect(!ctx.timedOut());
}

test "zix fix: Context, a past deadline is expired" {
    var seq: u32 = 1;

    const ctx = testContext(&seq).withDeadline(1);

    try std.testing.expectEqual(@as(?u64, 1), ctx.deadline_ns);
    try std.testing.expect(ctx.isExpired());
    try std.testing.expect(ctx.timedOut());
}

test "zix fix: Context, a huge timeout saturates instead of wrapping" {
    var seq: u32 = 1;

    const ctx = testContext(&seq).withTimeout(std.math.maxInt(u64));

    try std.testing.expectEqual(@as(?u64, std.math.maxInt(u64)), ctx.deadline_ns);
    try std.testing.expect(!ctx.isExpired());
}

test "zix fix: Context, ARENA_BYTES is 4096" {
    try std.testing.expectEqual(@as(usize, 4096), ARENA_BYTES);
}

