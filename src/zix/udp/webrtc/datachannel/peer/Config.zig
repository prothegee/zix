//! ZIX Webrtc datachannel peer Config
//!
//! ### file: src/zix/udp/webrtc/datachannel/peer/Config.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Setup for the channels on one association.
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
const registry = @import("../registry.zig");
const stream_id = @import("../stream_id.zig");

// --------------------------------------------------------- //
// Fields:

/// Which side of the DTLS handshake this endpoint was, which decides the identifiers it
/// opens on (RFC 8832 6).
role: stream_id.Role,
limits: registry.Limits = .{},

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc datachannel: Config, keeps the dtls role" {
    const config: Self = .{ .role = .DTLS_SERVER };

    try std.testing.expectEqual(stream_id.Role.DTLS_SERVER, config.role);
}

test "zix webrtc datachannel: Config, the default limits are the registry limits" {
    const config: Self = .{ .role = .DTLS_CLIENT };
    const limits: registry.Limits = .{};

    try std.testing.expectEqual(limits.max_channels, config.limits.max_channels);
}

