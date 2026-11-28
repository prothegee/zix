//! ZIX Http3 quic ConnClose
//!
//! ### file: src/zix/udp/http3/quic/ConnClose.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A parsed CONNECTION_CLOSE frame (RFC 9000 19.19). Only the QUIC variant 0x1c
//! carries a Frame Type.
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

/// True for the application variant 0x1d.
is_application: bool,
/// The QUIC or application error code.
error_code: u64,
/// The frame type that caused the close, 0 for the application variant.
frame_type: u64,
/// The reason phrase, a view into the payload.
reason: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: ConnClose, keeps every field" {
    const close: Self = .{
        .is_application = true,
        .error_code = 0x100,
        .frame_type = 0,
        .reason = "bye",
    };

    try std.testing.expect(close.is_application);
    try std.testing.expectEqual(@as(u64, 0x100), close.error_code);
    try std.testing.expectEqualStrings("bye", close.reason);
}

