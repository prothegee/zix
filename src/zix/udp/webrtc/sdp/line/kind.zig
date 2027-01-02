//! ZIX Webrtc sdp line kind
//!
//! ### file: src/zix/udp/webrtc/sdp/line/kind.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The line types RFC 8866 5 defines.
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
// Public:

/// The line types RFC 8866 5 defines.
pub const Kind = enum(u8) {
    VERSION = 'v',
    ORIGIN = 'o',
    SESSION_NAME = 's',
    INFORMATION = 'i',
    URI = 'u',
    EMAIL = 'e',
    PHONE = 'p',
    CONNECTION = 'c',
    BANDWIDTH = 'b',
    TIME = 't',
    REPEAT = 'r',
    ZONE = 'z',
    KEY = 'k',
    ATTRIBUTE = 'a',
    MEDIA = 'm',
    _,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sdp: line Kind, the value is the type character" {
    try std.testing.expectEqual(@as(u8, 'm'), @backingInt(Kind.MEDIA));
    try std.testing.expectEqual(@as(u8, 'a'), @backingInt(Kind.ATTRIBUTE));
}

test "zix webrtc sdp: line Kind, an unknown character keeps its value" {
    const unknown: Kind = @fromBackingInt(@as(u8, 'x'));

    try std.testing.expectEqual(@as(u8, 'x'), @backingInt(unknown));
}

