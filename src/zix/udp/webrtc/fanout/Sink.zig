//! ZIX Webrtc fanout Sink
//!
//! ### file: src/zix/udp/webrtc/fanout/Sink.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The one call a handler's broadcast goes through, and the worker it goes to.
//!
//! ### note:
//!
//! Usage:
//! ```zig
//! const sink: fanout.Sink = .{ .worker = @ptrCast(self), .deliver = deliverBroadcast };
//!
//! _ = sink.broadcast(sender_address, now_ms, .STRING, "hello everyone");
//! ```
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
const fanout = @import("../fanout.zig");

const IpAddress = std.Io.net.IpAddress;

// --------------------------------------------------------- //
// Fields:

/// The worker behind the call, passed back to it untouched.
worker: *anyopaque,
deliver: fanout.DeliverFn,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Take one message to every peer but the one it came from.
///
/// Param:
/// from - IpAddress (the peer that sent it, which is skipped)
/// now_ms - u64 (monotonic milliseconds)
/// kind - Kind
/// bytes - []const u8 (copied by whatever queues them, so the caller's buffer may be reused)
///
/// Return:
/// - usize (how many peers took it)
pub fn broadcast(
    self: Self,
    from: IpAddress,
    now_ms: u64,
    kind: fanout.Kind,
    bytes: []const u8,
) usize {
    return self.deliver(self.worker, from, now_ms, kind, bytes);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const TEST_SENDER: IpAddress = .{ .ip4 = .{
    .bytes = .{ 127, 0, 0, 1 },
    .port = 5000,
} };

/// What a worker does with a broadcast, stood in for so this file is testable on its own.
const TestWorker = struct {
    calls: usize = 0,
    last_from: ?IpAddress = null,
    last_kind: fanout.Kind = .STRING,
    last_bytes: []const u8 = &.{},
    reach: usize = 0,

    fn deliver(
        worker: *anyopaque,
        from: IpAddress,
        now_ms: u64,
        kind: fanout.Kind,
        bytes: []const u8,
    ) usize {
        _ = now_ms;

        const self: *TestWorker = @ptrCast(@alignCast(worker));

        self.calls += 1;
        self.last_from = from;
        self.last_kind = kind;
        self.last_bytes = bytes;

        return self.reach;
    }

    fn sink(self: *TestWorker) Self {
        return .{
            .worker = @ptrCast(self),
            .deliver = deliver,
        };
    }
};

test "zix webrtc: fanout sink, a broadcast reaches the worker with everything it was given" {
    var worker: TestWorker = .{ .reach = 3 };

    const took = worker.sink().broadcast(TEST_SENDER, 4242, .BINARY, "payload");

    try std.testing.expectEqual(@as(usize, 3), took);
    try std.testing.expectEqual(@as(usize, 1), worker.calls);
    try std.testing.expect(worker.last_from.?.eql(&TEST_SENDER));
    try std.testing.expectEqual(fanout.Kind.BINARY, worker.last_kind);
    try std.testing.expectEqualStrings("payload", worker.last_bytes);
}

test "zix webrtc: fanout sink, a room with nobody else in it answers zero rather than failing" {
    var worker: TestWorker = .{ .reach = 0 };

    try std.testing.expectEqual(
        @as(usize, 0),
        worker.sink().broadcast(TEST_SENDER, 0, .STRING, "alone"),
    );
    try std.testing.expectEqual(@as(usize, 1), worker.calls);
}

