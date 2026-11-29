//! ZIX Http3 h3 StreamRequest
//!
//! ### file: src/zix/udp/http3/h3/StreamRequest.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A decoded request with the client bidi stream it arrived on, the response goes
//! back on the same stream (RFC 9114 6.1).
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
const DecodedRequest = @import("DecodedRequest.zig");

// --------------------------------------------------------- //
// Fields:

/// The client bidi stream ID.
stream_id: u64,
/// The decoded request.
request: DecodedRequest,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 h3: StreamRequest, keeps the stream ID and the request" {
    const pair: Self = .{
        .stream_id = 4,
        .request = .{
            .method = "GET",
            .path = "/",
        },
    };

    try std.testing.expectEqual(@as(u64, 4), pair.stream_id);
    try std.testing.expectEqualStrings("/", pair.request.path);
}

