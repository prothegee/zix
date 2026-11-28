//! ZIX Http3 h3 message kind
//!
//! ### file: src/zix/udp/http3/h3/message_kind.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Whether an HTTP/3 message is a request or a response (RFC 9114 4.3).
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

/// One message kind.
pub const MessageKind = enum {
    request,
    response,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 h3: message kind, has the two kinds" {
    try std.testing.expectEqual(@as(usize, 2), @typeInfo(MessageKind).@"enum".field_names.len);
}

test "zix http3 h3: message kind, response is the second kind" {
    try std.testing.expectEqual(@as(u1, 1), @backingInt(MessageKind.response));
}

