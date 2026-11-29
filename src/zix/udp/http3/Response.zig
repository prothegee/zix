//! ZIX Http3 Response
//!
//! ### file: src/zix/udp/http3/Response.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The response a handler fills: status, body, content type, and content
//! coding. The engine frames it after the handler returns.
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
const ContentEncoding = @import("content_encoding.zig").ContentEncoding;

// --------------------------------------------------------- //
// Fields:

/// The HTTP status.
status: u16 = 200,
/// The body. Handler-owned or static memory, copied or pinned by the engine.
body: []const u8 = "",
/// The content type. Kept for the handler API, not sent on the wire yet: only
/// :status and content-encoding are QPACK-encoded.
content_type: []const u8 = "text/plain",
/// The coding `body` is already encoded with. Not identity sends a
/// content-encoding field (RFC 9114 4.1). The engine never compresses.
content_encoding: ContentEncoding = .identity,
/// Whether send was called. A handler error after it keeps the response.
sent: bool = false,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Set the HTTP status.
///
/// Param:
/// status - u16 (the status code)
///
/// Return:
/// - void
pub fn setStatus(self: *Self, status: u16) void {
    self.status = status;
}

/// Set the body and mark the response sent.
///
/// Param:
/// body - []const u8 (the body)
///
/// Return:
/// - void
pub fn send(self: *Self, body: []const u8) void {
    self.body = body;
    self.sent = true;
}

/// Set the coding of the body. The handler must have encoded `body` with it.
///
/// Param:
/// encoding - ContentEncoding (the coding)
///
/// Return:
/// - void
pub fn setContentEncoding(self: *Self, encoding: ContentEncoding) void {
    self.content_encoding = encoding;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3: Response, defaults to an unsent 200 text/plain" {
    const res: Self = .{};

    try std.testing.expectEqual(@as(u16, 200), res.status);
    try std.testing.expectEqualStrings("text/plain", res.content_type);
    try std.testing.expectEqual(ContentEncoding.identity, res.content_encoding);
    try std.testing.expect(!res.sent);
}

test "zix http3: Response, send sets the body and marks it sent" {
    var res: Self = .{};
    res.send("hello");

    try std.testing.expectEqualStrings("hello", res.body);
    try std.testing.expect(res.sent);
}

test "zix http3: Response, setStatus keeps the status" {
    var res: Self = .{};
    res.setStatus(413);

    try std.testing.expectEqual(@as(u16, 413), res.status);
    try std.testing.expect(!res.sent);
}

test "zix http3: Response, setContentEncoding keeps the coding" {
    var res: Self = .{};
    res.setContentEncoding(.br);

    try std.testing.expectEqual(ContentEncoding.br, res.content_encoding);
}

test "zix http3: Response, an empty send is still sent" {
    var res: Self = .{};
    res.send("");

    try std.testing.expect(res.sent);
}

