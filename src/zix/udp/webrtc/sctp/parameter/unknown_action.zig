//! ZIX Webrtc sctp parameter unknown action
//!
//! ### file: src/zix/udp/webrtc/sctp/parameter/unknown_action.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What an endpoint does with a parameter type it does not recognise (RFC 9260 3.2.1 Table 3).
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
const parameter = @import("../parameter.zig");

// --------------------------------------------------------- //
// Public:

/// What an endpoint does with a parameter type it does not recognise (RFC 9260 3.2.1 Table 3).
pub const UnknownAction = enum {
    /// Stop reading parameters in this chunk.
    STOP,
    /// Stop reading parameters in this chunk and report the type back.
    STOP_AND_REPORT,
    /// Ignore this parameter and read the next one.
    SKIP,
    /// Ignore this parameter, read the next one, and report the type back.
    SKIP_AND_REPORT,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: parameter unknown action, the top two bits of the type decide it" {
    try std.testing.expectEqual(
        UnknownAction.STOP,
        parameter.unknownAction(@fromBackingInt(@intCast(0x0000))),
    );
    try std.testing.expectEqual(
        UnknownAction.STOP,
        parameter.unknownAction(@fromBackingInt(@intCast(0x3FFF))),
    );
    try std.testing.expectEqual(
        UnknownAction.STOP_AND_REPORT,
        parameter.unknownAction(@fromBackingInt(@intCast(0x4000))),
    );
    try std.testing.expectEqual(
        UnknownAction.SKIP,
        parameter.unknownAction(@fromBackingInt(@intCast(0x8000))),
    );
    try std.testing.expectEqual(
        UnknownAction.SKIP_AND_REPORT,
        parameter.unknownAction(@fromBackingInt(@intCast(0xC000))),
    );
}

test "zix webrtc sctp: parameter unknown action, extension types keep the RFC action" {
    // A peer without partial reliability reports the flag back instead of failing the handshake.
    try std.testing.expectEqual(
        UnknownAction.SKIP_AND_REPORT,
        parameter.unknownAction(.FORWARD_TSN_SUPPORTED),
    );
    try std.testing.expectEqual(
        UnknownAction.SKIP,
        parameter.unknownAction(.SUPPORTED_EXTENSIONS),
    );

    // A cookie that cannot be understood has to stop the handshake, not be skipped.
    try std.testing.expectEqual(UnknownAction.STOP, parameter.unknownAction(.STATE_COOKIE));
}

