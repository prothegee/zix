//! ZIX Webrtc sctp teardown
//!
//! ### file: src/zix/udp/webrtc/sctp/teardown.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! SCTP teardown chunks: SHUTDOWN, SHUTDOWN ACK, SHUTDOWN COMPLETE, ABORT
//! (RFC 9260 3.3.7, 3.3.8, 3.3.9, 3.3.13).
//!
//! ### note:
//!
//! - The graceful close is a three-step handshake. SHUTDOWN says "I have no more data and here
//!   is what I have received", SHUTDOWN ACK answers once the sender's own queue is empty, and
//!   SHUTDOWN COMPLETE closes it. Only SHUTDOWN carries a body.
//! - ABORT is one-way and never answered. RFC 9260 3.3.7 is explicit: an endpoint that receives
//!   an ABORT must not answer with one, or two endpoints that disagree trade aborts forever.
//! - The T bit says the verification tag in the packet was copied from the packet that caused
//!   this one, rather than being the tag the peer expects. It is how an endpoint answers a
//!   packet for an association it has no state for, which it cannot do with the right tag
//!   because it does not know it (RFC 9260 8.4, 8.5.1).
//! - DATA chunks must not be bundled with an ABORT, and control chunks bundled with one must be
//!   placed before it. That is a packet composition rule, enforced where packets are built.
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
const error_cause = @import("error_cause.zig");

// --------------------------------------------------------- //
// Private:

/// Map a error cause error onto the same condition of this module.
fn errorCauseError(err: error_cause.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_SctpErrorCause_BadLength => Error.ZixWebrtc_SctpTeardown_BadLength,
        error.ZixWebrtc_SctpErrorCause_NoSpace => Error.ZixWebrtc_SctpTeardown_NoSpace,
        error.ZixWebrtc_SctpErrorCause_Truncated => Error.ZixWebrtc_SctpTeardown_Truncated,
    };
}

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// A cause length below the cause header size.
    ZixWebrtc_SctpTeardown_BadLength,
    /// The output buffer is too small.
    ZixWebrtc_SctpTeardown_NoSpace,
    /// A body shorter than the chunk type requires.
    ZixWebrtc_SctpTeardown_Truncated,
};

/// Body of a SHUTDOWN chunk: the cumulative TSN ack, and nothing else.
pub const SHUTDOWN_VALUE_LEN: usize = 4;

/// Flag bit saying the verification tag was reflected rather than looked up.
pub const FLAG_T: u8 = 0x01;

/// A parsed ABORT chunk, borrowing the bytes it was read from.
pub const Abort = @import("teardown/Abort.zig");

/// Read the cumulative TSN ack out of a SHUTDOWN chunk.
///
/// Note:
/// - A SHUTDOWN cannot report gaps, so its cumulative TSN ack must never be read as a renege on
///   blocks a previous SACK reported (RFC 9260 3.3.8).
///
/// Param:
/// value - []const u8 (chunk value)
///
/// Return:
/// - u32 cumulative TSN ack
/// - Error.ZixWebrtc_SctpTeardown_Truncated if the body is shorter than 4 bytes
pub fn readShutdown(value: []const u8) Error!u32 {
    if (value.len < SHUTDOWN_VALUE_LEN) return Error.ZixWebrtc_SctpTeardown_Truncated;

    return std.mem.readInt(u32, value[0..4], .big);
}

/// Build the body of a SHUTDOWN chunk.
///
/// Param:
/// out - []u8
/// cumulative_tsn_ack - u32 (highest TSN received with no gap before it)
///
/// Return:
/// - []const u8 chunk value
/// - Error.ZixWebrtc_SctpTeardown_NoSpace
pub fn writeShutdown(out: []u8, cumulative_tsn_ack: u32) Error![]const u8 {
    if (out.len < SHUTDOWN_VALUE_LEN) return Error.ZixWebrtc_SctpTeardown_NoSpace;

    std.mem.writeInt(u32, out[0..4], cumulative_tsn_ack, .big);

    return out[0..SHUTDOWN_VALUE_LEN];
}

/// Chunk flags for a SHUTDOWN COMPLETE or an ABORT.
///
/// Param:
/// reflected - bool (true when the packet's verification tag was copied from the peer's packet)
///
/// Return:
/// - u8
pub fn teardownFlags(reflected: bool) u8 {
    return if (reflected) FLAG_T else 0;
}

/// Whether a SHUTDOWN COMPLETE or ABORT reflected the verification tag.
///
/// Param:
/// flags - u8 (the chunk's flags byte)
///
/// Return:
/// - bool
pub fn isReflected(flags: u8) bool {
    return flags & FLAG_T != 0;
}

/// Read an ABORT chunk.
///
/// Note:
/// - An ABORT with broken framing is discarded silently (RFC 9260 3.3.7), so the error here ends
///   in a drop and never in a reply.
///
/// Param:
/// flags - u8 (the chunk's flags byte, which holds the T bit)
/// value - []const u8 (chunk value, zero or more causes)
///
/// Return:
/// - Abort borrowing `value`
/// - Error.ZixWebrtc_SctpTeardown_Truncated, Error.ZixWebrtc_SctpTeardown_BadLength if the cause
///   region is malformed
pub fn readAbort(flags: u8, value: []const u8) Error!Abort {
    error_cause.validate(value) catch |err| return errorCauseError(err);

    return .{
        .reflected = isReflected(flags),
        .causes = value,
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: teardown shutdown, the cumulative TSN round trips" {
    var buf: [8]u8 = undefined;
    const value = try writeShutdown(&buf, 0x0A0B0C0D);

    try std.testing.expectEqual(@as(usize, 4), value.len);
    try std.testing.expectEqual(@as(u32, 0x0A0B0C0D), try readShutdown(value));
}

test "zix webrtc sctp: teardown shutdown, a body shorter than the field errors" {
    const short: [3]u8 = .{ 0, 0, 0 };

    try std.testing.expectError(error.ZixWebrtc_SctpTeardown_Truncated, readShutdown(&short));
}

test "zix webrtc sctp: teardown shutdown, a buffer too small errors" {
    var buf: [3]u8 = undefined;

    try std.testing.expectError(error.ZixWebrtc_SctpTeardown_NoSpace, writeShutdown(&buf, 1));
}

test "zix webrtc sctp: teardown shutdown, a body longer than the field reads four bytes" {
    // Bundling rules never make this happen, but a trailing byte must not turn into an error.
    const padded: [8]u8 = .{ 0, 0, 0, 9, 0xFF, 0xFF, 0xFF, 0xFF };

    try std.testing.expectEqual(@as(u32, 9), try readShutdown(&padded));
}

test "zix webrtc sctp: teardown flags, the T bit is set only when the tag was reflected" {
    try std.testing.expectEqual(@as(u8, 0), teardownFlags(false));
    try std.testing.expectEqual(FLAG_T, teardownFlags(true));

    try std.testing.expect(!isReflected(0));
    try std.testing.expect(isReflected(FLAG_T));
}

test "zix webrtc sctp: teardown flags, the reserved bits are ignored when reading" {
    // RFC 9260 3.3.7 reserves the other seven bits and says to ignore them on receipt.
    try std.testing.expect(isReflected(0xFF));
    try std.testing.expect(!isReflected(0xFE));
}

test "zix webrtc sctp: teardown abort, a bare abort carries no causes" {
    const abort = try readAbort(0, &.{});

    try std.testing.expect(!abort.reflected);
    try std.testing.expect(abort.firstCause() == null);
    try std.testing.expect(!abort.hasCause(.PROTOCOL_VIOLATION));
}

test "zix webrtc sctp: teardown abort, the reflected bit and the first cause both come back" {
    var buf: [32]u8 = undefined;
    const causes = try error_cause.writeProtocolViolation(&buf, "bad tag");

    const abort = try readAbort(FLAG_T, causes);

    try std.testing.expect(abort.reflected);
    try std.testing.expectEqual(error_cause.Code.PROTOCOL_VIOLATION, abort.firstCause().?.code);
    try std.testing.expectEqualStrings("bad tag", abort.firstCause().?.value);
}

test "zix webrtc sctp: teardown abort, several causes are all searchable" {
    var buf: [64]u8 = undefined;
    var pos: usize = 0;

    pos += (try error_cause.writeOutOfResource(buf[pos..])).len;
    pos += (try error_cause.writeUserInitiatedAbort(buf[pos..], "closing")).len;

    const abort = try readAbort(0, buf[0..pos]);

    try std.testing.expectEqual(error_cause.Code.OUT_OF_RESOURCE, abort.firstCause().?.code);
    try std.testing.expect(abort.hasCause(.USER_INITIATED_ABORT));
    try std.testing.expect(!abort.hasCause(.STALE_COOKIE));
}

test "zix webrtc sctp: teardown abort, a malformed cause region errors" {
    const broken: [4]u8 = .{ 0x00, 0x0C, 0x00, 0x40 };

    try std.testing.expectError(error.ZixWebrtc_SctpTeardown_Truncated, readAbort(0, &broken));
}

test "zix webrtc sctp: teardown abort, a user abort reason survives the round trip" {
    var buf: [32]u8 = undefined;
    const causes = try error_cause.writeUserInitiatedAbort(&buf, "peer went away");

    const abort = try readAbort(0, causes);

    try std.testing.expectEqualStrings("peer went away", abort.firstCause().?.value);
}

