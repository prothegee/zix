//! ZIX Http3 content encoding
//!
//! ### file: src/zix/udp/http3/content_encoding.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The content coding a handler picks for its response body. gzip and br are single
//! indexed field lines in the QPACK static table.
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

/// One content coding. `identity` sends no content-encoding field, `gzip` and `br`
/// are static entries 43 and 42 (RFC 9204 Appendix A).
pub const ContentEncoding = enum {
    identity,
    gzip,
    br,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3: content encoding, has the three codings" {
    try std.testing.expectEqual(
        @as(usize, 3),
        @typeInfo(ContentEncoding).@"enum".field_names.len,
    );
}

test "zix http3: content encoding, identity is the first coding" {
    try std.testing.expectEqual(@as(u2, 0), @backingInt(ContentEncoding.identity));
}

