//! ZIX Http3 quic ConnIdPool
//!
//! ### file: src/zix/udp/http3/quic/ConnIdPool.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The pool of connection IDs a peer issued to us (RFC 9000 5.1.1), held against
//! active_connection_id_limit.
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
const NewConnId = @import("NewConnId.zig");

// --------------------------------------------------------- //
// Fields:

/// Our active_connection_id_limit.
limit: u64,
/// The highest Sequence Number seen.
highest_seq: u64 = 0,
/// The Retire Prior To floor, it only advances.
retire_floor: u64 = 0,

const Self = @This();

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// More active IDs than active_connection_id_limit: CONNECTION_ID_LIMIT_ERROR
    ZixHttp3_ConnIdPool_ConnectionIdLimitError,
};

/// The number of connection IDs not yet retired (RFC 9000 5.1.1).
///
/// Note:
/// - Issuance is sequential, so the count is highest + 1 minus the retire floor.
///
/// Return:
/// - u64 (the active count)
pub fn active(self: Self) u64 {
    return self.highest_seq + 1 - self.retire_floor;
}

/// Account a validated NEW_CONNECTION_ID frame (RFC 9000 19.15).
///
/// Note:
/// - A Retire Prior To that does not advance the floor is ignored.
/// - `frame` comes from `stream.parseNewConnectionId`, so retire_prior_to <= seq.
///
/// Param:
/// frame - NewConnId (the validated fields)
///
/// Return:
/// - void
/// - Error.ZixHttp3_ConnIdPool_ConnectionIdLimitError past the limit
pub fn onNewConnectionId(self: *Self, frame: NewConnId) Error!void {
    if (frame.seq > self.highest_seq) self.highest_seq = frame.seq;
    if (frame.retire_prior_to > self.retire_floor) self.retire_floor = frame.retire_prior_to;

    if (self.active() > self.limit) return Error.ZixHttp3_ConnIdPool_ConnectionIdLimitError;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testFrame(seq: u64, retire_prior_to: u64) NewConnId {
    return .{
        .seq = seq,
        .retire_prior_to = retire_prior_to,
        .length = 8,
    };
}

test "zix http3 quic: ConnIdPool, counts the active IDs" {
    var pool: Self = .{
        .limit = 2,
    };
    try pool.onNewConnectionId(testFrame(1, 0));

    try std.testing.expectEqual(@as(u64, 2), pool.active());
}

test "zix http3 quic: ConnIdPool, past the limit is ConnectionIdLimitError" {
    var pool: Self = .{
        .limit = 2,
    };
    try pool.onNewConnectionId(testFrame(1, 0));

    try std.testing.expectError(
        Error.ZixHttp3_ConnIdPool_ConnectionIdLimitError,
        pool.onNewConnectionId(testFrame(2, 0)),
    );
}

test "zix http3 quic: ConnIdPool, retiring keeps the count within the limit" {
    var pool: Self = .{
        .limit = 2,
    };
    try pool.onNewConnectionId(testFrame(1, 0));
    try pool.onNewConnectionId(testFrame(2, 1));

    try std.testing.expectEqual(@as(u64, 2), pool.active());
}

test "zix http3 quic: ConnIdPool, a lower Retire Prior To is ignored" {
    var pool: Self = .{
        .limit = 2,
    };
    try pool.onNewConnectionId(testFrame(2, 1));
    try pool.onNewConnectionId(testFrame(2, 0));

    try std.testing.expectEqual(@as(u64, 1), pool.retire_floor);
}

