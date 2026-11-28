//! ZIX Http3 quic FlowLimit
//!
//! ### file: src/zix/udp/http3/quic/FlowLimit.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A receiver advertised byte limit, per stream or per connection (RFC 9000 4.1).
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

// --------------------------------------------------------- //
// Fields:

/// The advertised limit, an absolute offset. It only ever grows.
limit: u64,
/// The highest offset consumed so far.
used: u64 = 0,

const Self = @This();

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// Data past the advertised limit: FLOW_CONTROL_ERROR
    ZixHttp3_FlowLimit_FlowControlError,
};

/// Account data arriving up to absolute offset `end` (RFC 9000 4.1).
///
/// Param:
/// end - u64 (the end offset of the received data)
///
/// Return:
/// - void
/// - Error.ZixHttp3_FlowLimit_FlowControlError when `end` is past the limit
pub fn consume(self: *Self, end: u64) Error!void {
    if (end > self.limit) return Error.ZixHttp3_FlowLimit_FlowControlError;
    if (end > self.used) self.used = end;
}

/// Apply a MAX_DATA or MAX_STREAM_DATA advertisement (RFC 9000 4.1): a value that
/// does not raise the limit is ignored.
///
/// Param:
/// new_limit - u64 (the advertised limit)
///
/// Return:
/// - void
pub fn advertise(self: *Self, new_limit: u64) void {
    if (new_limit > self.limit) self.limit = new_limit;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: FlowLimit, consume up to the limit keeps the highest offset" {
    var flow: Self = .{
        .limit = 100,
    };
    try flow.consume(80);
    try flow.consume(40);

    try std.testing.expectEqual(@as(u64, 80), flow.used);
}

test "zix http3 quic: FlowLimit, past the limit is FlowControlError" {
    var flow: Self = .{
        .limit = 1000,
    };
    try flow.consume(1000);

    try std.testing.expectError(Error.ZixHttp3_FlowLimit_FlowControlError, flow.consume(1001));
}

test "zix http3 quic: FlowLimit, advertise raises the limit" {
    var flow: Self = .{
        .limit = 100,
    };
    flow.advertise(200);
    try flow.consume(150);

    try std.testing.expectEqual(@as(u64, 150), flow.used);
}

test "zix http3 quic: FlowLimit, a smaller advertisement is ignored" {
    var flow: Self = .{
        .limit = 200,
    };
    flow.advertise(50);

    try std.testing.expectEqual(@as(u64, 200), flow.limit);
}

