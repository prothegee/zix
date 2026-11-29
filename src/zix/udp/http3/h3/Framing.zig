//! ZIX Http3 h3 Framing
//!
//! ### file: src/zix/udp/http3/h3/Framing.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Which one-shot and terminal frames a response packet carries around the request
//! stream content.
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

/// HANDSHAKE_DONE (RFC 9001 7.5), first 1-RTT response of a connection only.
handshake_done: bool = true,
/// The server control stream with SETTINGS, first 1-RTT response only.
control: bool = true,
/// An application CONNECTION_CLOSE with H3_NO_ERROR after the response.
close: bool = false,
/// A MAX_STREAMS (bidi) frame to this cumulative value, when due (RFC 9000 19.11).
max_streams_bidi: ?u64 = null,
/// A MAX_DATA frame to this cumulative value, when due (RFC 9000 19.9).
max_data: ?u64 = null,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 h3: Framing, defaults to the first response of a connection" {
    const framing: Self = .{};

    try std.testing.expect(framing.handshake_done);
    try std.testing.expect(framing.control);
    try std.testing.expect(!framing.close);
    try std.testing.expect(framing.max_streams_bidi == null);
    try std.testing.expect(framing.max_data == null);
}

