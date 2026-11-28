//! ZIX fix handler
//!
//! ### file: src/zix/tcp/fix/handler.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Handler contract of routed FIX application messages, and the call that
//! builds the request, response, and context trio around it.
//!
//! ### note:
//!
//! A handler that returns an error without sending anything is answered with a
//! Reject (35=3) naming the failed MsgSeqNum. A handler that already sent, or
//! swallowed its own error, gets nothing extra.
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
const msg_type = @import("msg_type.zig");
const parser = @import("parser.zig");
const Field = @import("Field.zig");
const BuildField = @import("BuildField.zig");
const Request = @import("Request.zig");
const Response = @import("Response.zig");
const Context = @import("Context.zig");
const Session = @import("Session.zig");

// --------------------------------------------------------- //
// Private:

/// Reject text (tag 58) after a handler error. It says nothing about the
/// failure: the counterparty is not the audience for a server-side fault.
const HANDLER_ERROR_TEXT: []const u8 = "handler error";

/// Answer a failed handler with a Reject, unless it already sent a message.
fn answerFailure(res: *Response, fields: []const Field) void {
    if (res.sent) return;

    const extra = [_]BuildField{
        .{
            .tag = .RefSeqNum,
            .value = parser.getField(fields, .MsgSeqNum) orelse "0",
        },
        .{
            .tag = .Text,
            .value = HANDLER_ERROR_TEXT,
        },
    };

    res.sendMessage(msg_type.Reject, &extra) catch |err| switch (err) {
        // Best effort: the peer is gone, there is no one left to tell.
        error.ZixFix_Response_MessageTooLarge,
        error.ZixFix_Response_BrokenPipe,
        => {},
    };
}

// --------------------------------------------------------- //
// Public:

/// Routed application message handler.
///
/// Param:
/// req - *Request (fields of the received message)
/// res - *Response (reply builder)
/// ctx - *Context (session identity, io, deadline)
///
/// Return:
/// - anyerror!void (an error with nothing sent is answered with a Reject)
pub const HandlerFn = *const fn (req: *Request, res: *Response, ctx: *Context) anyerror!void;

/// Build the trio for one message and run handler_fn.
///
/// Param:
/// handler_fn - HandlerFn (the routed handler)
/// fields - []const Field (parsed fields of the message)
/// ctx - *Context (per-message context, its fd and sequence feed the response)
///
/// Return:
/// - void
pub fn invokeHandler(handler_fn: HandlerFn, fields: []const Field, ctx: *Context) void {
    var req: Request = .{ .fields = fields };
    var res: Response = .{
        .sender_comp_id = ctx.sender_comp_id,
        .target_comp_id = ctx.target_comp_id,
        ._fd = ctx._fd,
        ._seq_out = ctx._seq_out,
        ._io = ctx.io,
    };

    handler_fn(&req, &res, ctx) catch |err| switch (err) {
        else => answerFailure(&res, fields),
    };
}

/// Run handler_fn for one message of a logged-on session.
///
/// Note:
/// - The context gets a fresh stack arena of Context.ARENA_BYTES and a
///   deadline of now + handler_timeout_ms when that is not 0.
///
/// Param:
/// handler_fn - HandlerFn (the routed handler)
/// fields - []const Field (parsed fields of the message)
/// session - *Session (peer CompID and outbound sequence)
/// comp_id - []const u8 (our SenderCompID)
/// handler_timeout_ms - u32 (default deadline, 0 for none)
/// fd - std.posix.fd_t (connection fd)
/// io - std.Io (io of the connection)
///
/// Return:
/// - void
pub fn runHandler(
    handler_fn: HandlerFn,
    fields: []const Field,
    session: *Session,
    comp_id: []const u8,
    handler_timeout_ms: u32,
    fd: std.posix.fd_t,
    io: std.Io,
) void {
    var arena: [Context.ARENA_BYTES]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&arena);
    var ctx: Context = .{
        .sender_comp_id = session.peer(),
        .target_comp_id = comp_id,
        .io = io,
        .allocator = fba.allocator(),
        ._fd = fd,
        ._seq_out = &session.seq_out,
    };
    if (handler_timeout_ms > 0) ctx.setTimeout(handler_timeout_ms);

    invokeHandler(handler_fn, fields, &ctx);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const builtin = @import("builtin");
const wire = @import("wire.zig");
const socket_pair = @import("../../utils/socket/pair.zig");

const posix_only = builtin.target.os.tag != .windows;

/// Placeholder fd: Windows descriptors are handles, POSIX ones are ints.
const TEST_FD: std.posix.fd_t = if (posix_only) -1 else std.os.windows.INVALID_HANDLE_VALUE;

/// MsgType seen by testCaptureHandler.
var test_seen_msgtype: []const u8 = "";

fn testCaptureHandler(req: *Request, res: *Response, ctx: *Context) anyerror!void {
    _ = ctx;
    test_seen_msgtype = req.getField(.MsgType) orelse "";

    try res.sendMessage(msg_type.Heartbeat, &.{});
}

/// Returns an error having sent nothing. The engine owes the peer a Reject.
fn testFailBeforeAnswer(_: *Request, _: *Response, _: *Context) anyerror!void {
    return error.TestHandlerBoom;
}

/// Answers, then fails. The engine must not add a Reject on top.
fn testAnswerThenFail(_: *Request, res: *Response, _: *Context) anyerror!void {
    const extra = [_]BuildField{
        .{
            .tag = .ClOrdID,
            .value = "ORD1",
        },
    };
    try res.sendMessage(msg_type.ExecutionReport, &extra);

    return error.TestHandlerBoom;
}

/// Swallows its own failure. The engine adds nothing.
fn testSwallowFailure(_: *Request, res: *Response, _: *Context) anyerror!void {
    res.sendMessage(msg_type.ExecutionReport, &.{}) catch |err| switch (err) {
        else => return error.TestHandlerBoom,
    };
}

/// Run handler_fn over a socket pair and return what the peer received.
fn testWireOf(handler_fn: HandlerFn, buf: []u8) ![]u8 {
    var fds: [2]std.posix.fd_t = undefined;
    try socket_pair.open(std.testing.io, &fds);
    defer _ = std.posix.system.close(fds[0]);

    var arena: [Context.ARENA_BYTES]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&arena);
    var seq: u32 = 1;
    var ctx: Context = .{
        .sender_comp_id = "CLIENT",
        .target_comp_id = "SERVER",
        .io = std.testing.io,
        .allocator = fba.allocator(),
        ._fd = fds[1],
        ._seq_out = &seq,
    };
    const fields = [_]Field{
        .{
            .tag = .MsgType,
            .value = "D",
        },
        .{
            .tag = .MsgSeqNum,
            .value = "77",
        },
    };

    invokeHandler(handler_fn, &fields, &ctx);
    // Closed before the read, so the peer sees EOF instead of blocking.
    _ = std.posix.system.close(fds[1]);

    var filled: usize = 0;
    while (filled < buf.len) {
        const got = try std.posix.read(fds[0], buf[filled..]);
        if (got == 0) break;

        filled += got;
    }

    return buf[0..filled];
}

fn testCountMessages(bytes: []const u8) usize {
    return std.mem.count(u8, bytes, "8=" ++ wire.VERSION);
}

/// Context seen by testCaptureContext.
var test_seen_peer: []const u8 = "";
var test_seen_deadline: ?u64 = null;

fn testCaptureContext(_: *Request, _: *Response, ctx: *Context) anyerror!void {
    test_seen_peer = ctx.sender_comp_id;
    test_seen_deadline = ctx.deadline_ns;
}

test "zix fix: handler, invokeHandler reaches the handler with the fields" {
    if (comptime !posix_only) return error.SkipZigTest;

    test_seen_msgtype = "";
    var buf: [wire.MAX_MSG_SIZE]u8 = undefined;

    const got = try testWireOf(testCaptureHandler, &buf);

    try std.testing.expectEqualStrings("D", test_seen_msgtype);
    try std.testing.expectEqual(@as(usize, 1), testCountMessages(got));
}

test "zix fix: handler, an error with nothing sent is answered with a Reject" {
    if (comptime !posix_only) return error.SkipZigTest;

    var buf: [wire.MAX_MSG_SIZE]u8 = undefined;

    const got = try testWireOf(testFailBeforeAnswer, &buf);

    try std.testing.expectEqual(@as(usize, 1), testCountMessages(got));
    try std.testing.expect(std.mem.indexOf(u8, got, "35=" ++ msg_type.Reject) != null);
    try std.testing.expect(std.mem.indexOf(u8, got, "45=77") != null);
    try std.testing.expect(std.mem.indexOf(u8, got, "58=handler error") != null);
}

test "zix fix: handler, an error after an answer gets no Reject" {
    if (comptime !posix_only) return error.SkipZigTest;

    var buf: [wire.MAX_MSG_SIZE]u8 = undefined;

    const got = try testWireOf(testAnswerThenFail, &buf);

    try std.testing.expectEqual(@as(usize, 1), testCountMessages(got));
    try std.testing.expect(std.mem.indexOf(u8, got, "35=" ++ msg_type.Reject) == null);
}

test "zix fix: handler, a swallowed error gets nothing from the engine" {
    if (comptime !posix_only) return error.SkipZigTest;

    var buf: [wire.MAX_MSG_SIZE]u8 = undefined;

    const got = try testWireOf(testSwallowFailure, &buf);

    try std.testing.expectEqual(@as(usize, 1), testCountMessages(got));
    try std.testing.expect(std.mem.indexOf(u8, got, "35=" ++ msg_type.Reject) == null);
}

test "zix fix: handler, Reject without MsgSeqNum refers to 0" {
    if (comptime !posix_only) return error.SkipZigTest;

    var fds: [2]std.posix.fd_t = undefined;
    try socket_pair.open(std.testing.io, &fds);
    defer _ = std.posix.system.close(fds[0]);
    defer _ = std.posix.system.close(fds[1]);

    var seq: u32 = 1;
    var res: Response = .{
        .sender_comp_id = "CLIENT",
        .target_comp_id = "SERVER",
        ._fd = fds[1],
        ._seq_out = &seq,
        ._io = std.testing.io,
    };
    answerFailure(&res, &.{});

    var buf: [wire.MAX_MSG_SIZE]u8 = undefined;
    const len = try std.posix.read(fds[0], &buf);
    try std.testing.expect(std.mem.indexOf(u8, buf[0..len], "45=0\x01") != null);
}

test "zix fix: handler, runHandler passes the session peer" {
    var session: Session = .{};
    _ = session.remember("CLIENT");
    test_seen_peer = "";

    runHandler(testCaptureContext, &.{}, &session, "ZIX", 0, TEST_FD, std.testing.io);

    try std.testing.expectEqualStrings("CLIENT", test_seen_peer);
}

test "zix fix: handler, runHandler without a timeout sets no deadline" {
    var session: Session = .{};
    test_seen_deadline = 1;

    runHandler(testCaptureContext, &.{}, &session, "ZIX", 0, TEST_FD, std.testing.io);

    try std.testing.expect(test_seen_deadline == null);
}

test "zix fix: handler, runHandler with a timeout sets a deadline" {
    var session: Session = .{};
    test_seen_deadline = null;

    runHandler(testCaptureContext, &.{}, &session, "ZIX", 500, TEST_FD, std.testing.io);

    try std.testing.expect(test_seen_deadline != null);
}

