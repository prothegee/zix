//! ZIX Webrtc sctp chunk unknown action
//!
//! ### file: src/zix/udp/webrtc/sctp/chunk/unknown_action.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What an endpoint does with a chunk type it does not recognise (RFC 9260 3.2 Table 2).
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
const chunk = @import("../chunk.zig");

// --------------------------------------------------------- //
// Public:

/// What an endpoint does with a chunk type it does not recognise (RFC 9260 3.2 Table 2).
pub const UnknownAction = enum {
    /// Discard this chunk and every chunk after it in the packet.
    STOP,
    /// Discard the rest of the packet and answer with an Unrecognized Chunk Type error.
    STOP_AND_REPORT,
    /// Ignore this chunk and keep going.
    SKIP,
    /// Ignore this chunk, keep going, and answer with an Unrecognized Chunk Type error.
    SKIP_AND_REPORT,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: chunk unknown action, the top two bits of the type decide it" {
    try std.testing.expectEqual(
        UnknownAction.STOP,
        chunk.unknownAction(@fromBackingInt(@intCast(0))),
    );
    try std.testing.expectEqual(
        UnknownAction.STOP,
        chunk.unknownAction(@fromBackingInt(@intCast(63))),
    );
    try std.testing.expectEqual(
        UnknownAction.STOP_AND_REPORT,
        chunk.unknownAction(@fromBackingInt(@intCast(64))),
    );
    try std.testing.expectEqual(
        UnknownAction.STOP_AND_REPORT,
        chunk.unknownAction(@fromBackingInt(@intCast(127))),
    );
    try std.testing.expectEqual(
        UnknownAction.SKIP,
        chunk.unknownAction(@fromBackingInt(@intCast(128))),
    );
    try std.testing.expectEqual(
        UnknownAction.SKIP,
        chunk.unknownAction(@fromBackingInt(@intCast(191))),
    );
    try std.testing.expectEqual(
        UnknownAction.SKIP_AND_REPORT,
        chunk.unknownAction(@fromBackingInt(@intCast(192))),
    );
    try std.testing.expectEqual(
        UnknownAction.SKIP_AND_REPORT,
        chunk.unknownAction(@fromBackingInt(@intCast(255))),
    );
}

test "zix webrtc sctp: chunk unknown action, the extensions carry the action their RFC expects" {
    // A peer without stream reset must ignore a RE-CONFIG rather than drop the packet holding
    // it.
    try std.testing.expectEqual(UnknownAction.SKIP, chunk.unknownAction(.RE_CONFIG));
    try std.testing.expectEqual(UnknownAction.SKIP, chunk.unknownAction(.PAD));
    try std.testing.expectEqual(
        UnknownAction.SKIP_AND_REPORT,
        chunk.unknownAction(.FORWARD_TSN),
    );
}

