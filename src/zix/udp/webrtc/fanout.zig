//! ZIX Webrtc fanout
//!
//! ### file: src/zix/udp/webrtc/fanout.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! WebRTC fan-out: how a handler reaches the peers its worker holds besides the one it was
//! called for.
//!
//! ### note:
//!
//! - What a fan-out reaches is the peers of ONE worker. That is every peer under `.ASYNC`, which
//!   runs a single worker, and the share the kernel's REUSEPORT hash put on this core under
//!   `.EPOLL` and `.URING`. A room that has to span cores belongs on `.ASYNC`.
//! - Delivery counts rather than fails. A fan-out to a room where one peer has no channel open
//!   yet still reaches everybody else, so the count is what came back and there is no error to
//!   handle.
//! - Nothing here knows what a peer or a channel is. Keeping the call this narrow is what lets
//!   the application surface offer a broadcast without reaching into the peer table (Context.zig
//!   cannot import it, the table is built out of connections that are built on top of it).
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
const payload = @import("datachannel/payload.zig");

const IpAddress = std.Io.net.IpAddress;

// --------------------------------------------------------- //
// Public:

/// Which of the two payload kinds a broadcast travels as (RFC 8831 6.6).
pub const Kind = payload.Kind;

/// What a worker offers a handler: take these bytes to everyone but `from`, and say how many
/// took them.
pub const DeliverFn = *const fn (
    worker: *anyopaque,
    from: IpAddress,
    now_ms: u64,
    kind: Kind,
    bytes: []const u8,
) usize;

/// The one call a handler's broadcast goes through, and the worker it goes to.
pub const Sink = @import("fanout/Sink.zig");

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testDeliver(worker: *anyopaque, _: IpAddress, now_ms: u64, _: Kind, bytes: []const u8) usize {
    const seen: *u64 = @ptrCast(@alignCast(worker));
    seen.* = now_ms;

    return bytes.len;
}

test "zix webrtc: fanout, a DeliverFn is handed the worker and the clock" {
    const deliver: DeliverFn = testDeliver;
    const from = try IpAddress.parse("127.0.0.1", 5000);
    var seen: u64 = 0;

    try std.testing.expectEqual(@as(usize, 3), deliver(&seen, from, 42, .STRING, "abc"));
    try std.testing.expectEqual(@as(u64, 42), seen);
}

test "zix webrtc: fanout, an empty message reaches the DeliverFn" {
    const deliver: DeliverFn = testDeliver;
    const from = try IpAddress.parse("127.0.0.1", 5000);
    var seen: u64 = 0;

    try std.testing.expectEqual(@as(usize, 0), deliver(&seen, from, 1, .BINARY, ""));
}

