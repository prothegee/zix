//! ZIX Http3 handler
//!
//! ### file: src/zix/udp/http3/handler.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The HandlerFn contract and invokeHandler, which builds the per-request
//! Context, runs the handler, and turns an unanswered handler error into a 500.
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
const Request = @import("Request.zig");
const Response = @import("Response.zig");
const Context = @import("Context.zig");

// --------------------------------------------------------- //
// Public:

/// The application request handler.
///
/// Param:
/// req - *const Request (the decoded request, valid for the call)
/// res - *Response (filled by the handler)
/// ctx - *Context (stream ID, io, scratch allocator, deadline)
///
/// Return:
/// - anyerror!void (an error with nothing sent is answered 500)
pub const HandlerFn = *const fn (
    req: *const Request,
    res: *Response,
    ctx: *Context,
) anyerror!void;

/// Build the Context and run the handler.
///
/// Note:
/// - A handler error with nothing sent becomes one 500 with an empty body. A
///   sent response is never overwritten.
/// - The Context gets a fresh stack arena of Context.ARENA_BYTES.
///
/// Param:
/// handler - HandlerFn (a Router dispatch or a bare handler)
/// req - *const Request (already decoded)
/// res - *Response (defaults, filled by the handler)
/// stream_id - u64 (the QUIC request stream ID)
/// io - std.Io (carried on Context)
/// deadline_ns - ?u64 (from config.handler_timeout_ms)
/// public_dir - []const u8 (static root, carried on Context for the router)
///
/// Return:
/// - ?u32 (the static cache slot still pinned for this response, the caller
///   releases it once the body is sent, null when not static)
pub inline fn invokeHandler(
    handler: HandlerFn,
    req: *const Request,
    res: *Response,
    stream_id: u64,
    io: std.Io,
    deadline_ns: ?u64,
    public_dir: []const u8,
) ?u32 {
    var arena: [Context.ARENA_BYTES]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&arena);
    var ctx: Context = .{
        .stream_id = stream_id,
        .deadline_ns = deadline_ns,
        .io = io,
        .allocator = fba.allocator(),
        .public_dir = public_dir,
    };

    handler(req, res, &ctx) catch |err| switch (err) {
        else => if (!res.sent) {
            res.status = 500;
            res.body = "";
        },
    };

    return ctx.static_slot;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

/// Scratch the body handler formats into, so its reply outlives the call.
threadlocal var test_reply_buf: [64]u8 = undefined;

/// Stream ID and deadline the capture handler saw.
var test_seen_stream: u64 = 0;
var test_seen_deadline: ?u64 = null;

fn testEchoPath(req: *const Request, res: *Response, _: *Context) anyerror!void {
    res.setStatus(200);
    res.send(req.path);
}

fn testNegotiate(req: *const Request, res: *Response, _: *Context) anyerror!void {
    if (std.mem.indexOf(u8, req.accept_encoding, "br") != null) {
        res.setContentEncoding(.br);
        res.send("<brotli-bytes>");

        return;
    }

    res.send("<identity-bytes>");
}

fn testBodyEcho(req: *const Request, res: *Response, _: *Context) anyerror!void {
    const fmt_args = .{
        req.bodyReceived(),
        req.body,
    };
    const printed = std.fmt.bufPrint(&test_reply_buf, "{d}:{s}", fmt_args);
    const reply = printed catch |err| switch (err) {
        error.NoSpaceLeft => "0:",
    };

    res.send(reply);
}

fn testFailBeforeSend(_: *const Request, _: *Response, _: *Context) anyerror!void {
    return error.TestHandlerBoom;
}

fn testFailAfterSend(_: *const Request, res: *Response, _: *Context) anyerror!void {
    res.send("partial");

    return error.TestHandlerBoom;
}

fn testCapture(_: *const Request, res: *Response, ctx: *Context) anyerror!void {
    test_seen_stream = ctx.stream_id;
    test_seen_deadline = ctx.deadline_ns;
    ctx.static_slot = 7;
    res.send(ctx.public_dir);
}

fn testUseArena(_: *const Request, res: *Response, ctx: *Context) anyerror!void {
    const scratch = try ctx.allocator.alloc(u8, Context.ARENA_BYTES / 2);
    @memset(scratch, 'a');
    res.send("arena");
}

fn testArenaOverflow(_: *const Request, _: *Response, ctx: *Context) anyerror!void {
    _ = try ctx.allocator.alloc(u8, Context.ARENA_BYTES + 1);
}

test "zix http3: handler, a bare handler fills the response" {
    const req: Request = .{
        .method = "GET",
        .path = "/hello",
        .authority = "example.com",
    };
    var res: Response = .{};

    const slot = invokeHandler(testEchoPath, &req, &res, 0, std.testing.io, null, "");

    try std.testing.expect(slot == null);
    try std.testing.expectEqual(@as(u16, 200), res.status);
    try std.testing.expectEqualStrings("/hello", res.body);
    try std.testing.expect(res.sent);
}

test "zix http3: handler, content-encoding follows accept-encoding" {
    const br_req: Request = .{
        .method = "GET",
        .path = "/x",
        .accept_encoding = "gzip, deflate, br",
    };
    const plain_req: Request = .{
        .method = "GET",
        .path = "/x",
    };
    var br_res: Response = .{};
    var plain_res: Response = .{};

    _ = invokeHandler(testNegotiate, &br_req, &br_res, 0, std.testing.io, null, "");
    _ = invokeHandler(testNegotiate, &plain_req, &plain_res, 0, std.testing.io, null, "");

    try std.testing.expectEqualStrings("<brotli-bytes>", br_res.body);
    try std.testing.expect(br_res.content_encoding == .br);
    try std.testing.expect(plain_res.content_encoding == .identity);
}

test "zix http3: handler, the body and its count reach the handler" {
    const req: Request = .{
        .method = "POST",
        .path = "/upload",
        .body = "20",
        .body_received = 2,
    };
    var res: Response = .{};
    _ = invokeHandler(testBodyEcho, &req, &res, 0, std.testing.io, null, "");

    try std.testing.expectEqualStrings("2:20", res.body);
    try std.testing.expectEqual(@as(u16, 200), res.status);
}

test "zix http3: handler, an error with nothing sent is 500" {
    const req: Request = .{
        .method = "GET",
        .path = "/boom",
    };
    var res: Response = .{};
    _ = invokeHandler(testFailBeforeSend, &req, &res, 0, std.testing.io, null, "");

    try std.testing.expectEqual(@as(u16, 500), res.status);
    try std.testing.expectEqualStrings("", res.body);
}

test "zix http3: handler, an error after send keeps the response" {
    const req: Request = .{
        .method = "GET",
        .path = "/partial",
    };
    var res: Response = .{};
    _ = invokeHandler(testFailAfterSend, &req, &res, 0, std.testing.io, null, "");

    try std.testing.expectEqual(@as(u16, 200), res.status);
    try std.testing.expectEqualStrings("partial", res.body);
}

test "zix http3: handler, Context carries the stream, deadline, root, and pin" {
    const req: Request = .{
        .method = "GET",
        .path = "/",
    };
    var res: Response = .{};
    const slot = invokeHandler(testCapture, &req, &res, 12, std.testing.io, 99, "./public");

    try std.testing.expectEqual(@as(u64, 12), test_seen_stream);
    try std.testing.expectEqual(@as(?u64, 99), test_seen_deadline);
    try std.testing.expectEqualStrings("./public", res.body);
    try std.testing.expectEqual(@as(?u32, 7), slot);
}

test "zix http3: handler, the stack arena serves the handler" {
    const req: Request = .{
        .method = "GET",
        .path = "/",
    };
    var res: Response = .{};
    _ = invokeHandler(testUseArena, &req, &res, 0, std.testing.io, null, "");

    try std.testing.expectEqualStrings("arena", res.body);
}

test "zix http3: handler, an allocation past the arena is 500" {
    const req: Request = .{
        .method = "GET",
        .path = "/",
    };
    var res: Response = .{};
    _ = invokeHandler(testArenaOverflow, &req, &res, 0, std.testing.io, null, "");

    try std.testing.expectEqual(@as(u16, 500), res.status);
}

