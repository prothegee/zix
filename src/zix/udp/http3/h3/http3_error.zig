//! ZIX Http3 h3 http3 error
//!
//! ### file: src/zix/udp/http3/h3/http3_error.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The HTTP/3 error codes (RFC 9114 8.1).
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

/// One error code, the tag is the wire value.
pub const Http3Error = enum(u64) {
    no_error = 0x0100,
    general_protocol_error = 0x0101,
    internal_error = 0x0102,
    stream_creation_error = 0x0103,
    closed_critical_stream = 0x0104,
    frame_unexpected = 0x0105,
    frame_error = 0x0106,
    excessive_load = 0x0107,
    id_error = 0x0108,
    settings_error = 0x0109,
    missing_settings = 0x010a,
    request_rejected = 0x010b,
    request_cancelled = 0x010c,
    request_incomplete = 0x010d,
    message_error = 0x010e,
    connect_error = 0x010f,
    version_fallback = 0x0110,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 h3: http3 error, values follow RFC 9114 8.1" {
    try std.testing.expectEqual(@as(u64, 0x0100), @backingInt(Http3Error.no_error));
    try std.testing.expectEqual(@as(u64, 0x0105), @backingInt(Http3Error.frame_unexpected));
    try std.testing.expectEqual(@as(u64, 0x0110), @backingInt(Http3Error.version_fallback));
}

test "zix http3 h3: http3 error, has the seventeen codes" {
    try std.testing.expectEqual(@as(usize, 17), @typeInfo(Http3Error).@"enum".field_names.len);
}

