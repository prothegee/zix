//! ZIX Webrtc sctp chunk type
//!
//! ### file: src/zix/udp/webrtc/sctp/chunk/type.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Chunk types this build knows (RFC 9260 3.2 Table 1, plus the two extensions in use).
//!
//! ### note:
//!
//! - Non-exhaustive on purpose. An unknown type still has to be represented, because what
//!   happens next is decided from its number, see `unknownAction`.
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
// Public:

/// Chunk types this build knows (RFC 9260 3.2 Table 1, plus the two extensions in use).
///
/// Note:
/// - Non-exhaustive on purpose. An unknown type still has to be represented, because what
///   happens next is decided from its number, see `unknownAction`.
pub const Type = enum(u8) {
    DATA = 0,
    INIT = 1,
    INIT_ACK = 2,
    SACK = 3,
    HEARTBEAT = 4,
    HEARTBEAT_ACK = 5,
    ABORT = 6,
    SHUTDOWN = 7,
    SHUTDOWN_ACK = 8,
    ERROR = 9,
    COOKIE_ECHO = 10,
    COOKIE_ACK = 11,
    ECNE = 12,
    CWR = 13,
    SHUTDOWN_COMPLETE = 14,
    /// RFC 6525 stream reconfiguration, which is how a data channel closes.
    RE_CONFIG = 130,
    /// RFC 4820 padding, required for path MTU probes under DTLS (RFC 8261 6.2).
    PAD = 132,
    /// RFC 3758 partial reliability.
    FORWARD_TSN = 192,
    _,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: chunk Type, values are the registered numbers" {
    try std.testing.expectEqual(@as(u8, 0), @backingInt(Type.DATA));
    try std.testing.expectEqual(@as(u8, 130), @backingInt(Type.RE_CONFIG));
    try std.testing.expectEqual(@as(u8, 192), @backingInt(Type.FORWARD_TSN));
}

test "zix webrtc sctp: chunk Type, an unknown number keeps its value" {
    const unknown: Type = @fromBackingInt(@as(u8, 255));

    try std.testing.expectEqual(@as(u8, 255), @backingInt(unknown));
}

