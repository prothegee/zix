//! ZIX Http3 Request
//!
//! ### file: src/zix/udp/http3/Request.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A decoded HTTP/3 request as the handler sees it: method, path, authority,
//! body, and the accept-encoding value.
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

/// The :method value.
method: []const u8,
/// The :path value, query string included.
path: []const u8,
/// The :authority value, empty when absent.
authority: []const u8 = "",
/// The body bytes handed to this handler, empty when none. Borrowed from the
/// connection decode buffer, valid only for the handler call.
body: []const u8 = "",
/// Body bytes decoded off the wire. Read through bodyReceived.
body_received: u64 = 0,
/// Whether the client finished the request and `body` holds all of it. Read
/// through bodyComplete.
body_complete: bool = true,
/// The client's accept-encoding value, empty when it sent none.
accept_encoding: []const u8 = "",

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Body bytes the engine decoded off the wire, HTTP/3 framing excluded.
///
/// Note:
/// - Counted from the DATA frames, never from content-length.
/// - Above `body.len` means bytes arrived that `body` does not hold.
///
/// Return:
/// - u64 (received body bytes)
pub fn bodyReceived(self: Self) u64 {
    return self.body_received;
}

/// Whether the client finished the request and every byte it sent is in `body`.
///
/// Note:
/// - False means the stream was not ended, or the body was split and only a
///   part is delivered. Check it before parsing `body` as a whole document.
/// - True for a request without a body (RFC 9114 4.1).
///
/// Return:
/// - bool
pub fn bodyComplete(self: Self) bool {
    return self.body_complete;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3: Request, without a body nothing is received or missing" {
    const req: Self = .{
        .method = "GET",
        .path = "/",
    };

    try std.testing.expectEqual(@as(usize, 0), req.body.len);
    try std.testing.expectEqual(@as(u64, 0), req.bodyReceived());
    try std.testing.expect(req.bodyComplete());
}

test "zix http3: Request, a short body reports more received than held" {
    const req: Self = .{
        .method = "POST",
        .path = "/upload",
        .body = "20",
        .body_received = 4,
        .body_complete = false,
    };

    try std.testing.expectEqual(@as(u64, 4), req.bodyReceived());
    try std.testing.expect(req.bodyReceived() != req.body.len);
    try std.testing.expect(!req.bodyComplete());
}

test "zix http3: Request, defaults to empty authority and accept-encoding" {
    const req: Self = .{
        .method = "GET",
        .path = "/x",
    };

    try std.testing.expectEqual(@as(usize, 0), req.authority.len);
    try std.testing.expectEqual(@as(usize, 0), req.accept_encoding.len);
}

