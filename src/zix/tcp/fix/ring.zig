//! ZIX fix ring
//!
//! ### file: src/zix/tcp/fix/ring.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Resumable FIX session of the .URING worker: answer every whole message in
//! the received bytes, and the idle heartbeat tick between receives.
//!
//! ### note:
//!
//! processRing writes through writer.writeAllFD, so with the worker sink
//! installed the whole batch leaves in one ring send. heartbeatTick writes
//! straight to fd, it runs between receive and send cycles.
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
const wire = @import("wire.zig");
const parser = @import("parser.zig");
const checksum = @import("checksum.zig");
const admin = @import("admin.zig");
const handler = @import("handler.zig");
const writer = @import("writer.zig");
const Field = @import("Field.zig");
const Session = @import("Session.zig");
const ServeOpts = @import("ServeOpts.zig");
const RingResult = @import("RingResult.zig");

// --------------------------------------------------------- //
// Private:

/// Answer one whole message.
///
/// Return:
/// - true to keep serving
/// - false when the session ends: malformed message, bad checksum, no
///   MsgType, an answer that cannot be built, or a closing answer
fn answerOne(
    session: *Session,
    comp_id: []const u8,
    opts: ServeOpts,
    raw: []const u8,
    fd: std.posix.fd_t,
    io: std.Io,
) bool {
    var fields: [wire.MAX_FIELDS]Field = undefined;
    const count = parser.parseFields(raw, &fields) catch |err| switch (err) {
        // A malformed message ends the session, as a bad checksum does.
        error.ZixFix_Parser_TooManyFields,
        error.ZixFix_Parser_BadTag,
        => return false,
    };
    const parsed = fields[0..count];

    if (!checksum.verifyChecksum(raw)) return false;

    const msgtype = parser.getField(parsed, .MsgType) orelse return false;
    const seq_in = parser.seqNum(parsed);

    if (opts.handler) |handler_fn| {
        if (!admin.isAdmin(msgtype) and session.loggedOn()) {
            handler.runHandler(
                handler_fn,
                parsed,
                session,
                comp_id,
                opts.handler_timeout_ms,
                fd,
                io,
            );
            if (opts.logger) |logger| {
                logger.session(msgtype, session.peer(), comp_id, seq_in, "dispatch");
            }

            return true;
        }
    }

    var reply_buf: [wire.MAX_MSG_SIZE]u8 = undefined;
    const reply = admin.answer(
        &reply_buf,
        session,
        comp_id,
        opts.default_heartbeat_secs,
        parsed,
        msgtype,
    ) catch |err| switch (err) {
        // No answer can be built: end the session.
        error.ZixFix_Admin_CompIdTooLong,
        error.ZixFix_Admin_MessageTooLarge,
        => return false,
    };

    writer.writeAllFD(io, fd, reply.bytes) catch |err| switch (err) {
        // The sink marked itself failed, the worker closes after this pass.
        error.ZixFix_Writer_BrokenPipe => {},
    };

    const sender = parser.getField(parsed, .SenderCompID) orelse "";
    if (opts.logger) |logger| logger.session(msgtype, sender, comp_id, seq_in, reply.label);

    return !reply.close;
}

// --------------------------------------------------------- //
// Public:

/// Answer every whole message at the front of recv.
///
/// Note:
/// - The caller installs writer.tl_resp_sink, owns recv, and moves the bytes
///   after result.consumed to the front.
///
/// Param:
/// session - *Session (state of the connection, kept across passes)
/// comp_id - []const u8 (our SenderCompID)
/// opts - ServeOpts (logger, handler, and timeouts)
/// recv - []const u8 (received bytes not consumed yet)
/// fd - std.posix.fd_t (connection fd)
/// io - std.Io (io handed to a routed handler)
///
/// Return:
/// - RingResult (consumed bytes, close flag, served count)
pub fn processRing(
    session: *Session,
    comp_id: []const u8,
    opts: ServeOpts,
    recv: []const u8,
    fd: std.posix.fd_t,
    io: std.Io,
) RingResult {
    var result: RingResult = .{};

    while (parser.findMessageEnd(recv[result.consumed..])) |end| {
        const raw = recv[result.consumed..][0..end];
        result.consumed += end;
        result.served += 1;

        if (!answerOne(session, comp_id, opts, raw, fd, io)) {
            result.close = true;

            return result;
        }
    }

    return result;
}

/// Heartbeat tick of one connection.
///
/// Note:
/// - Only a logged-on session silent for hb_ms gets a message: a TestRequest
///   first, a Logout on the next silent tick.
///
/// Param:
/// session - *Session (peer, sequence, and heartbeat state)
/// comp_id - []const u8 (our SenderCompID)
/// fd - std.posix.fd_t (connection fd)
/// now_ms - u64 (monotonic milliseconds, clock.monotonicMs)
/// hb_ms - u32 (heartbeat interval, 0 disables the tick)
///
/// Return:
/// - true when the Logout went out and the connection must be reaped
pub fn heartbeatTick(
    session: *Session,
    comp_id: []const u8,
    fd: std.posix.fd_t,
    now_ms: u64,
    hb_ms: u32,
) bool {
    if (hb_ms == 0 or !session.loggedOn()) return false;

    if (now_ms -| session.last_activity_ms < hb_ms) return false;

    const was_waiting = session.sent_test_request;
    var out: [wire.MAX_MSG_SIZE]u8 = undefined;
    const reply = admin.idle(&out, session, comp_id) catch |err| switch (err) {
        // Nothing can be built: reap only when the Logout was due.
        error.ZixFix_Admin_CompIdTooLong,
        error.ZixFix_Admin_MessageTooLarge,
        => return was_waiting,
    };

    writer.writeAllDirectFD(fd, reply.bytes) catch |err| switch (err) {
        // Best effort: a dead peer is reaped on its next receive or tick.
        error.ZixFix_Writer_BrokenPipe => {},
    };

    return reply.close;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const builtin = @import("builtin");

/// The ring code only compiles for Linux.
const linux_only = builtin.target.os.tag == .linux;

const msg_type = @import("msg_type.zig");
const builder = @import("builder.zig");
const socket_pair = @import("../../utils/socket/pair.zig");
const RespSink = @import("RespSink.zig");
const BuildField = @import("BuildField.zig");
const Request = @import("Request.zig");
const Response = @import("Response.zig");
const Context = @import("Context.zig");

/// Append one client message to buf at len, return the new length.
fn testAppend(buf: []u8, len: usize, seq: u32, msgtype: []const u8) !usize {
    return len + try builder.buildMessage(buf[len..], "CLIENT", "ZIX", seq, msgtype, &.{});
}

/// MsgType of every message in bytes, in order, joined by ','.
fn testTypes(bytes: []const u8, out: []u8) ![]const u8 {
    var len: usize = 0;
    var rest = bytes;
    while (parser.findMessageEnd(rest)) |end| {
        var fields: [wire.MAX_FIELDS]Field = undefined;
        const count = try parser.parseFields(rest[0..end], &fields);
        const msgtype = parser.getField(fields[0..count], .MsgType).?;
        if (len > 0) {
            out[len] = ',';
            len += 1;
        }
        @memcpy(out[len..][0..msgtype.len], msgtype);
        len += msgtype.len;
        rest = rest[end..];
    }

    return out[0..len];
}

/// Answer every routed message with an ExecutionReport.
fn testOrderHandler(_: *Request, res: *Response, _: *Context) anyerror!void {
    try res.sendMessage(msg_type.ExecutionReport, &.{});
}

fn testLoggedOn() Session {
    var session: Session = .{};
    _ = session.remember("CLIENT");

    return session;
}

test "zix fix: ring, processRing answers a batch into the sink" {
    if (comptime !linux_only) return error.SkipZigTest;

    var recv: [wire.MAX_MSG_SIZE]u8 = undefined;
    var len = try testAppend(&recv, 0, 1, msg_type.Logon);
    len = try testAppend(&recv, len, 2, msg_type.Heartbeat);
    len = try testAppend(&recv, len, 3, msg_type.NewOrderSingle);

    var staged: [wire.MAX_MSG_SIZE]u8 = undefined;
    var sink: RespSink = .{
        .fd = -1,
        .buf = &staged,
    };
    writer.tl_resp_sink = &sink;
    defer writer.tl_resp_sink = null;

    var session: Session = .{};
    const result = processRing(&session, "ZIX", .{}, recv[0..len], -1, std.testing.io);

    try std.testing.expectEqual(len, result.consumed);
    try std.testing.expectEqual(@as(usize, 3), result.served);
    try std.testing.expect(!result.close);

    var types: [64]u8 = undefined;
    try std.testing.expectEqualStrings("A,0,D", try testTypes(sink.buf[0..sink.len], &types));
}

test "zix fix: ring, processRing keeps a partial tail" {
    if (comptime !linux_only) return error.SkipZigTest;

    var recv: [wire.MAX_MSG_SIZE]u8 = undefined;
    const first = try testAppend(&recv, 0, 1, msg_type.Logon);
    const len = try testAppend(&recv, first, 2, msg_type.Heartbeat);

    var staged: [wire.MAX_MSG_SIZE]u8 = undefined;
    var sink: RespSink = .{
        .fd = -1,
        .buf = &staged,
    };
    writer.tl_resp_sink = &sink;
    defer writer.tl_resp_sink = null;

    var session: Session = .{};
    const result = processRing(&session, "ZIX", .{}, recv[0 .. len - 3], -1, std.testing.io);

    try std.testing.expectEqual(first, result.consumed);
    try std.testing.expectEqual(@as(usize, 1), result.served);
}

test "zix fix: ring, processRing closes after a Logout" {
    if (comptime !linux_only) return error.SkipZigTest;

    var recv: [wire.MAX_MSG_SIZE]u8 = undefined;
    var len = try testAppend(&recv, 0, 1, msg_type.Logout);
    len = try testAppend(&recv, len, 2, msg_type.Heartbeat);

    var staged: [wire.MAX_MSG_SIZE]u8 = undefined;
    var sink: RespSink = .{
        .fd = -1,
        .buf = &staged,
    };
    writer.tl_resp_sink = &sink;
    defer writer.tl_resp_sink = null;

    var session = testLoggedOn();
    const result = processRing(&session, "ZIX", .{}, recv[0..len], -1, std.testing.io);

    try std.testing.expect(result.close);
    try std.testing.expectEqual(@as(usize, 1), result.served);

    var types: [64]u8 = undefined;
    try std.testing.expectEqualStrings("5", try testTypes(sink.buf[0..sink.len], &types));
}

test "zix fix: ring, processRing closes on a bad checksum" {
    if (comptime !linux_only) return error.SkipZigTest;

    const bad = "8=FIX.4.2\x019=5\x0135=0\x0110=000\x01";

    var session = testLoggedOn();
    const result = processRing(&session, "ZIX", .{}, bad, -1, std.testing.io);

    try std.testing.expect(result.close);
    try std.testing.expectEqual(bad.len, result.consumed);
}

test "zix fix: ring, processRing routes after Logon" {
    if (comptime !linux_only) return error.SkipZigTest;

    var recv: [wire.MAX_MSG_SIZE]u8 = undefined;
    const len = try testAppend(&recv, 0, 2, msg_type.NewOrderSingle);

    var staged: [wire.MAX_MSG_SIZE]u8 = undefined;
    var sink: RespSink = .{
        .fd = -1,
        .buf = &staged,
    };
    writer.tl_resp_sink = &sink;
    defer writer.tl_resp_sink = null;

    var session = testLoggedOn();
    const opts: ServeOpts = .{ .handler = testOrderHandler };
    const result = processRing(&session, "ZIX", opts, recv[0..len], -1, std.testing.io);

    try std.testing.expect(!result.close);

    var types: [64]u8 = undefined;
    try std.testing.expectEqualStrings("8", try testTypes(sink.buf[0..sink.len], &types));
}

test "zix fix: ring, processRing on no whole message consumes nothing" {
    if (comptime !linux_only) return error.SkipZigTest;

    var session: Session = .{};
    const result = processRing(&session, "ZIX", .{}, "8=FIX.4.2\x0135=0", -1, std.testing.io);

    try std.testing.expectEqual(@as(usize, 0), result.consumed);
    try std.testing.expectEqual(@as(usize, 0), result.served);
    try std.testing.expect(!result.close);
}

test "zix fix: ring, heartbeatTick sends TestRequest then Logout" {
    if (comptime !linux_only) return error.SkipZigTest;

    var fds: [2]std.posix.fd_t = undefined;
    try socket_pair.open(std.testing.io, &fds);
    defer _ = std.posix.system.close(fds[0]);
    defer _ = std.posix.system.close(fds[1]);

    var session = testLoggedOn();

    try std.testing.expect(!heartbeatTick(&session, "ZIX", fds[1], 100, 200));
    try std.testing.expect(!session.sent_test_request);

    try std.testing.expect(!heartbeatTick(&session, "ZIX", fds[1], 1000, 200));
    try std.testing.expect(session.sent_test_request);

    var buf: [wire.MAX_MSG_SIZE]u8 = undefined;
    var types: [64]u8 = undefined;
    const first = try std.posix.read(fds[0], &buf);
    try std.testing.expectEqualStrings("1", try testTypes(buf[0..first], &types));

    try std.testing.expect(heartbeatTick(&session, "ZIX", fds[1], 2000, 200));

    const second = try std.posix.read(fds[0], &buf);
    try std.testing.expectEqualStrings("5", try testTypes(buf[0..second], &types));
}

test "zix fix: ring, heartbeatTick before Logon is a no-op" {
    if (comptime !linux_only) return error.SkipZigTest;

    var session: Session = .{};

    try std.testing.expect(!heartbeatTick(&session, "ZIX", -1, 99_999, 200));
    try std.testing.expect(!session.sent_test_request);
}

test "zix fix: ring, heartbeatTick with hb_ms 0 is a no-op" {
    if (comptime !linux_only) return error.SkipZigTest;

    var session = testLoggedOn();

    try std.testing.expect(!heartbeatTick(&session, "ZIX", -1, 99_999, 0));
    try std.testing.expect(!session.sent_test_request);
}

