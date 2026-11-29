//! ZIX Http3 h3 qpack qpack error
//!
//! ### file: src/zix/udp/http3/h3/qpack/qpack_error.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The QPACK error codes in the HTTP/3 error code registry (RFC 9204 6).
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

/// One QPACK error code, the tag is the wire value.
pub const QpackError = enum(u16) {
    decompression_failed = 0x0200,
    encoder_stream_error = 0x0201,
    decoder_stream_error = 0x0202,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 h3 qpack: qpack error, values follow RFC 9204 6" {
    try std.testing.expectEqual(@as(u16, 0x0200), @backingInt(QpackError.decompression_failed));
    try std.testing.expectEqual(@as(u16, 0x0201), @backingInt(QpackError.encoder_stream_error));
    try std.testing.expectEqual(@as(u16, 0x0202), @backingInt(QpackError.decoder_stream_error));
}

test "zix http3 h3 qpack: qpack error, has the three codes" {
    try std.testing.expectEqual(@as(usize, 3), @typeInfo(QpackError).@"enum".field_names.len);
}

