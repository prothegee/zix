//! ZIX Webrtc sctp error cause code
//!
//! ### file: src/zix/udp/webrtc/sctp/error_cause/code.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Cause codes (RFC 9260 3.3.10 Table 11).
//!
//! ### note:
//!
//! - Non-exhaustive. A peer may send a code from an extension this build does not implement, and
//!   an unknown reason is still worth reporting as a number.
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
const Iterator = @import("Iterator.zig");
const error_cause = @import("../error_cause.zig");

// --------------------------------------------------------- //
// Public:

/// Cause codes (RFC 9260 3.3.10 Table 11).
///
/// Note:
/// - Non-exhaustive. A peer may send a code from an extension this build does not implement, and
///   an unknown reason is still worth reporting as a number.
pub const Code = enum(u16) {
    /// A DATA chunk arrived on a stream that does not exist.
    INVALID_STREAM_IDENTIFIER = 1,
    MISSING_MANDATORY_PARAMETER = 2,
    /// The cookie in a COOKIE ECHO verified but had expired.
    STALE_COOKIE = 3,
    OUT_OF_RESOURCE = 4,
    UNRESOLVABLE_ADDRESS = 5,
    UNRECOGNIZED_CHUNK_TYPE = 6,
    INVALID_MANDATORY_PARAMETER = 7,
    UNRECOGNIZED_PARAMETERS = 8,
    /// A DATA chunk with a header and no payload.
    NO_USER_DATA = 9,
    COOKIE_RECEIVED_WHILE_SHUTTING_DOWN = 10,
    RESTART_WITH_NEW_ADDRESSES = 11,
    /// The application asked for the abort, and may have attached a reason.
    USER_INITIATED_ABORT = 12,
    /// The peer did something the protocol does not allow.
    PROTOCOL_VIOLATION = 13,
    _,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: error cause iterator, several causes come out in order" {
    var buf: [64]u8 = undefined;
    var pos: usize = 0;

    pos += (try error_cause.writeOutOfResource(buf[pos..])).len;
    pos += (try error_cause.writeStaleCookie(buf[pos..], 1_000)).len;
    pos += (try error_cause.writeProtocolViolation(buf[pos..], "x")).len;

    const region = buf[0..pos];
    try error_cause.validate(region);

    var iterator = Iterator.begin(region);
    try std.testing.expectEqual(Code.OUT_OF_RESOURCE, iterator.next().?.code);
    try std.testing.expectEqual(@as(u32, 1_000), iterator.next().?.staleness().?);
    try std.testing.expectEqual(Code.PROTOCOL_VIOLATION, iterator.next().?.code);
    try std.testing.expect(iterator.next() == null);
}

