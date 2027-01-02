//! ZIX Webrtc datachannel registry
//!
//! ### file: src/zix/udp/webrtc/datachannel/registry.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! WebRTC data channel registry (RFC 8831 6.4, RFC 8832 6).
//!
//! ### note:
//!
//! - Admission control lives here, because it is the only place that can see the whole set. A
//!   peer is free to open as many channels as the association has streams and to give each one a
//!   64 KiB label (RFC 8832 7), so a ceiling on both is the difference between a busy endpoint
//!   and one that has run out of memory.
//! - An identifier is free once its channel has been reported closed and removed, never before.
//!   Reusing one while the peer still has the old channel would attach the peer's messages to a
//!   channel it never opened.
//! - `find` hands back a pointer into the table, and `add` may move the table. Finish with one
//!   pointer before adding, which is a rule the callers in this directory follow rather than
//!   something the type can enforce.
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

/// Ceilings that keep one peer from making this endpoint hold memory it did not choose to.
pub const Limits = @import("registry/Limits.zig");

/// The channels on one association.
pub const Registry = @import("registry/Registry.zig");

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc datachannel: registry, a new registry is empty" {
    var channels = Registry.init(std.testing.allocator, .DTLS_SERVER, .{});
    defer channels.deinit();

    try std.testing.expect(channels.find(1) == null);
}

test "zix webrtc datachannel: registry, a zero ceiling takes no channel" {
    var channels = Registry.init(std.testing.allocator, .DTLS_SERVER, .{
        .max_channels = 0,
    });
    defer channels.deinit();

    try std.testing.expectError(
        error.ZixWebrtc_DatachannelRegistry_TooManyChannels,
        channels.add(.{
            .stream_identifier = 1,
            .opener = true,
        }, 128),
    );
}

