//! ZIX fix serve
//!
//! ### file: src/zix/tcp/fix/serve.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Blocking session loop of one FIX connection: read whole messages, answer
//! session messages, route or echo the rest, and drive the idle timers.
//!
//! ### note:
//!
//! Reads and session replies go through the std.Io stream reader and writer.
//! poll.zig is Unsupported on Windows, so there the heartbeat and idle
//! timeouts degrade to a blocking read, the same as the old tree.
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
const poll = @import("../../utils/socket/poll.zig");
const Field = @import("Field.zig");
const Session = @import("Session.zig");
const ServeOpts = @import("ServeOpts.zig");

// --------------------------------------------------------- //
// Private:

/// Receive buffer of one connection. Bytes past it without a message end
/// close the session with MessageTooLarge.
const RECV_BUF_SIZE: usize = wire.MAX_MSG_SIZE * 2;

const Inner = Error || admin.Error;

fn innerError(err: Inner) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixFix_Admin_CompIdTooLong => Error.ZixFix_Serve_CompIdTooLong,
        error.ZixFix_Admin_MessageTooLarge => Error.ZixFix_Serve_MessageTooLarge,
        error.ZixFix_Serve_CompIdTooLong => Error.ZixFix_Serve_CompIdTooLong,
        error.ZixFix_Serve_MessageTooLarge => Error.ZixFix_Serve_MessageTooLarge,
        error.ZixFix_Serve_WriteFailed => Error.ZixFix_Serve_WriteFailed,
    };
}

/// Wait budget of one read: the heartbeat interval, else the idle timeout.
fn waitBudget(opts: ServeOpts) u32 {
    if (opts.heartbeat_timeout_ms > 0) return opts.heartbeat_timeout_ms;

    return opts.conn_timeout_ms;
}

/// Whether fd turns readable within budget_ms.
///
/// Return:
/// - true when readable, when budget_ms is 0, or on Windows (no poll)
/// - false when the budget elapsed first
/// - null when poll itself failed
fn readable(fd: std.posix.fd_t, budget_ms: u32) ?bool {
    if (budget_ms == 0) return true;

    return poll.waitReady(fd, poll.READABLE, budget_ms) catch |err| switch (err) {
        // No poll on Windows: read and block, the timeouts degrade.
        error.ZixUtils_SocketPoll_Unsupported => true,
        error.ZixUtils_SocketPoll_Failed => null,
    };
}

/// Write one engine reply and flush it.
fn send(out: *std.Io.Writer, bytes: []const u8) Inner!void {
    out.writeAll(bytes) catch |err| switch (err) {
        error.WriteFailed => return Error.ZixFix_Serve_WriteFailed,
    };
    out.flush() catch |err| switch (err) {
        error.WriteFailed => return Error.ZixFix_Serve_WriteFailed,
    };
}

/// Fill reader until it holds a whole message, answering silence on the way.
///
/// Return:
/// - usize (end of the first buffered message)
/// - null when the session ends: peer closed, read or poll failed, silence
///   before Logon, idle timeout, or the Logout after an unanswered TestRequest
fn nextMessage(
    reader: *std.Io.Reader,
    out: *std.Io.Writer,
    fd: std.posix.fd_t,
    session: *Session,
    comp_id: []const u8,
    opts: ServeOpts,
) Inner!?usize {
    const budget = waitBudget(opts);

    while (true) {
        if (parser.findMessageEnd(reader.buffered())) |end| return end;

        if (reader.bufferedLen() >= reader.buffer.len) return Error.ZixFix_Serve_MessageTooLarge;

        const ready = readable(fd, budget) orelse return null;
        if (!ready) {
            if (opts.heartbeat_timeout_ms == 0 or !session.loggedOn()) return null;

            var idle_buf: [wire.MAX_MSG_SIZE]u8 = undefined;
            const reply = try admin.idle(&idle_buf, session, comp_id);
            try send(out, reply.bytes);
            if (reply.close) return null;

            continue;
        }

        reader.fillMore() catch |err| switch (err) {
            // Peer closed or the read failed: the session is over.
            error.EndOfStream,
            error.ReadFailed,
            => return null,
        };
    }
}

/// Answer one whole message.
///
/// Return:
/// - true to keep serving
/// - false when the session ends: malformed message, bad checksum, no
///   MsgType, or a closing answer
fn handleMessage(
    raw: []const u8,
    out: *std.Io.Writer,
    fd: std.posix.fd_t,
    io: std.Io,
    session: *Session,
    comp_id: []const u8,
    opts: ServeOpts,
) Inner!bool {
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
    const reply = try admin.answer(
        &reply_buf,
        session,
        comp_id,
        opts.default_heartbeat_secs,
        parsed,
        msgtype,
    );
    try send(out, reply.bytes);

    const sender = parser.getField(parsed, .SenderCompID) orelse "";
    if (opts.logger) |logger| logger.session(msgtype, sender, comp_id, seq_in, reply.label);

    return !reply.close;
}

fn serve(
    stream: std.Io.net.Stream,
    io: std.Io,
    comp_id: []const u8,
    opts: ServeOpts,
) Inner!void {
    var read_buf: [RECV_BUF_SIZE]u8 = undefined;
    var write_buf: [wire.MAX_MSG_SIZE]u8 = undefined;
    var stream_reader = stream.reader(io, &read_buf);
    var stream_writer = stream.writer(io, &write_buf);
    const reader = &stream_reader.interface;
    const out = &stream_writer.interface;
    const fd = stream.socket.handle;

    var session: Session = .{};
    while (try nextMessage(reader, out, fd, &session, comp_id, opts)) |end| {
        session.sent_test_request = false;

        const raw = reader.buffered()[0..end];
        const keep = try handleMessage(raw, out, fd, io, &session, comp_id, opts);
        reader.toss(end);
        if (!keep) return;
    }
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// No message end within the receive buffer, or a reply past
    /// wire.MAX_MSG_SIZE. E.Q.: error.ZixFix_Admin_MessageTooLarge
    ZixFix_Serve_MessageTooLarge,
    /// A session reply could not be written
    ZixFix_Serve_WriteFailed,
    /// E.Q.: error.ZixFix_Admin_CompIdTooLong
    ZixFix_Serve_CompIdTooLong,
};

/// Serve one FIX connection: Logon, route or echo loop, Logout.
///
/// Note:
/// - The stream is closed before return, on every path.
/// - A malformed message, a bad checksum, or a peer close ends the session
///   without an error.
///
/// Param:
/// stream - std.Io.net.Stream (accepted connection, owned from here)
/// io - std.Io (io of the connection)
/// comp_id - []const u8 (our SenderCompID)
/// opts - ServeOpts (logger, timeouts, and the optional handler)
///
/// Return:
/// - void when the session ends
/// - Error.ZixFix_Serve_MessageTooLarge when no message end fits the buffer
/// - Error.ZixFix_Serve_WriteFailed when a session reply cannot be written
/// - Error.ZixFix_Serve_CompIdTooLong when a Logon CompID is too long
pub fn serveConn(
    stream: std.Io.net.Stream,
    io: std.Io,
    comp_id: []const u8,
    opts: ServeOpts,
) Error!void {
    defer stream.close(io);

    serve(stream, io, comp_id, opts) catch |err| return innerError(err);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const builtin = @import("builtin");
const msg_type = @import("msg_type.zig");
const builder = @import("builder.zig");
const socket_pair = @import("../../utils/socket/pair.zig");
const BuildField = @import("BuildField.zig");
const Request = @import("Request.zig");
const Response = @import("Response.zig");
const Context = @import("Context.zig");

const posix_only = builtin.target.os.tag != .windows;

/// Client sequence number of the next testWrite message.
var test_client_seq: u32 = 1;

/// Write one client message to fd.
fn testWrite(fd: std.posix.fd_t, msgtype: []const u8, extra: []const BuildField) !void {
    var buf: [wire.MAX_MSG_SIZE]u8 = undefined;
    const len = try builder.buildMessage(&buf, "CLIENT", "ZIX", test_client_seq, msgtype, extra);
    test_client_seq += 1;

    var written: usize = 0;
    while (written < len) {
        const rc = std.posix.system.write(fd, buf[written..len].ptr, len - written);
        if (std.posix.errno(rc) != .SUCCESS) return error.TestWriteFailed;

        written += @intCast(rc);
    }
}

fn testLogon(fd: std.posix.fd_t) !void {
    const extra = [_]BuildField{
        .{
            .tag = .HeartBtInt,
            .value = "30",
        },
    };

    try testWrite(fd, msg_type.Logon, &extra);
}

/// Read everything until the server closes its end.
fn testDrain(fd: std.posix.fd_t, buf: []u8) ![]u8 {
    var filled: usize = 0;
    while (filled < buf.len) {
        const got = try std.posix.read(fd, buf[filled..]);
        if (got == 0) break;

        filled += got;
    }

    return buf[0..filled];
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

fn testStream(fd: std.posix.fd_t) std.Io.net.Stream {
    return .{
        .socket = .{
            .handle = fd,
            .address = .{ .ip4 = .unspecified(0) },
        },
    };
}

/// Answer every routed message with an ExecutionReport.
fn testOrderHandler(req: *Request, res: *Response, _: *Context) anyerror!void {
    const extra = [_]BuildField{
        .{
            .tag = .ClOrdID,
            .value = req.getField(.ClOrdID) orelse "",
        },
    };

    try res.sendMessage(msg_type.ExecutionReport, &extra);
}

/// Serve a pre-written client script over a socket pair, return the replies.
fn testRun(fds: [2]std.posix.fd_t, opts: ServeOpts, buf: []u8) ![]u8 {
    try serveConn(testStream(fds[1]), std.testing.io, "ZIX", opts);

    return testDrain(fds[0], buf);
}

fn testPair() ![2]std.posix.fd_t {
    test_client_seq = 1;
    var fds: [2]std.posix.fd_t = undefined;
    try socket_pair.open(std.testing.io, &fds);

    return fds;
}

test "zix fix: serve, Logon echo Logout" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer _ = std.posix.system.close(fds[0]);

    try testLogon(fds[0]);
    const order = [_]BuildField{
        .{
            .tag = .Symbol,
            .value = "AAPL",
        },
    };
    try testWrite(fds[0], msg_type.NewOrderSingle, &order);
    try testWrite(fds[0], msg_type.Logout, &.{});

    var buf: [wire.MAX_MSG_SIZE]u8 = undefined;
    const got = try testRun(fds, .{}, &buf);

    var types: [64]u8 = undefined;
    try std.testing.expectEqualStrings("A,D,5", try testTypes(got, &types));
    try std.testing.expect(std.mem.indexOf(u8, got, "55=AAPL\x01") != null);
}

test "zix fix: serve, Heartbeat and TestRequest are answered" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer _ = std.posix.system.close(fds[0]);

    try testLogon(fds[0]);
    try testWrite(fds[0], msg_type.Heartbeat, &.{});
    const ping = [_]BuildField{
        .{
            .tag = .TestReqID,
            .value = "PING",
        },
    };
    try testWrite(fds[0], msg_type.TestRequest, &ping);
    try testWrite(fds[0], msg_type.Logout, &.{});

    var buf: [wire.MAX_MSG_SIZE]u8 = undefined;
    const got = try testRun(fds, .{}, &buf);

    var types: [64]u8 = undefined;
    try std.testing.expectEqualStrings("A,0,0,5", try testTypes(got, &types));
    try std.testing.expect(std.mem.indexOf(u8, got, "112=PING\x01") != null);
}

test "zix fix: serve, a bad checksum closes the session" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer _ = std.posix.system.close(fds[0]);

    try testLogon(fds[0]);
    const bad = "8=FIX.4.2\x019=5\x0135=0\x0110=000\x01";
    _ = std.posix.system.write(fds[0], bad.ptr, bad.len);
    try testWrite(fds[0], msg_type.Heartbeat, &.{});

    var buf: [wire.MAX_MSG_SIZE]u8 = undefined;
    const got = try testRun(fds, .{}, &buf);

    var types: [64]u8 = undefined;
    try std.testing.expectEqualStrings("A", try testTypes(got, &types));
}

test "zix fix: serve, a message without MsgType closes the session" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer _ = std.posix.system.close(fds[0]);

    const head = "8=FIX.4.2\x0149=CLIENT\x01";
    var msg: [64]u8 = undefined;
    const sum = checksum.computeChecksum(head);
    const raw = try std.fmt.bufPrint(&msg, "{s}10={d:0>3}\x01", .{ head, sum });
    _ = std.posix.system.write(fds[0], raw.ptr, raw.len);

    var buf: [wire.MAX_MSG_SIZE]u8 = undefined;
    const got = try testRun(fds, .{}, &buf);

    try std.testing.expectEqual(@as(usize, 0), got.len);
}

test "zix fix: serve, a peer close ends the session" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer _ = std.posix.system.close(fds[0]);

    try testLogon(fds[0]);
    _ = std.posix.system.shutdown(fds[0], std.posix.SHUT.WR);

    var buf: [wire.MAX_MSG_SIZE]u8 = undefined;
    const got = try testRun(fds, .{}, &buf);

    var types: [64]u8 = undefined;
    try std.testing.expectEqualStrings("A", try testTypes(got, &types));
}

test "zix fix: serve, no message end within the buffer is MessageTooLarge" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer _ = std.posix.system.close(fds[0]);

    const junk: [RECV_BUF_SIZE]u8 = @splat('x');
    _ = std.posix.system.write(fds[0], &junk, junk.len);

    try std.testing.expectError(
        Error.ZixFix_Serve_MessageTooLarge,
        serveConn(testStream(fds[1]), std.testing.io, "ZIX", .{}),
    );
}

test "zix fix: serve, router dispatch answers after Logon" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer _ = std.posix.system.close(fds[0]);

    try testLogon(fds[0]);
    const order = [_]BuildField{
        .{
            .tag = .ClOrdID,
            .value = "ORD7",
        },
    };
    try testWrite(fds[0], msg_type.NewOrderSingle, &order);
    try testWrite(fds[0], msg_type.Logout, &.{});

    var buf: [wire.MAX_MSG_SIZE]u8 = undefined;
    const got = try testRun(fds, .{ .handler = testOrderHandler }, &buf);

    var types: [64]u8 = undefined;
    try std.testing.expectEqualStrings("A,8,5", try testTypes(got, &types));
    try std.testing.expect(std.mem.indexOf(u8, got, "11=ORD7\x01") != null);
    try std.testing.expect(std.mem.indexOf(u8, got, "34=2\x01") != null);
}

test "zix fix: serve, a message before Logon is echoed, not routed" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer _ = std.posix.system.close(fds[0]);

    try testWrite(fds[0], msg_type.NewOrderSingle, &.{});
    try testWrite(fds[0], msg_type.Logout, &.{});

    var buf: [wire.MAX_MSG_SIZE]u8 = undefined;
    const got = try testRun(fds, .{ .handler = testOrderHandler }, &buf);

    var types: [64]u8 = undefined;
    try std.testing.expectEqualStrings("D,5", try testTypes(got, &types));
}

test "zix fix: serve, heartbeat silence sends TestRequest then Logout" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer _ = std.posix.system.close(fds[0]);

    try testLogon(fds[0]);

    var buf: [wire.MAX_MSG_SIZE]u8 = undefined;
    const got = try testRun(fds, .{ .heartbeat_timeout_ms = 30 }, &buf);

    var types: [64]u8 = undefined;
    try std.testing.expectEqualStrings("A,1,5", try testTypes(got, &types));
}

test "zix fix: serve, heartbeat silence before Logon closes without a message" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer _ = std.posix.system.close(fds[0]);

    var buf: [wire.MAX_MSG_SIZE]u8 = undefined;
    const got = try testRun(fds, .{ .heartbeat_timeout_ms = 30 }, &buf);

    try std.testing.expectEqual(@as(usize, 0), got.len);
}

test "zix fix: serve, idle timeout closes after the last message" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer _ = std.posix.system.close(fds[0]);

    try testLogon(fds[0]);

    var buf: [wire.MAX_MSG_SIZE]u8 = undefined;
    const got = try testRun(fds, .{ .conn_timeout_ms = 30 }, &buf);

    var types: [64]u8 = undefined;
    try std.testing.expectEqualStrings("A", try testTypes(got, &types));
}

test "zix fix: serve, a Logon CompID past the cap is CompIdTooLong" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer _ = std.posix.system.close(fds[0]);

    const long: [Session.MAX_COMP_ID + 1]u8 = @splat('c');
    var buf: [wire.MAX_MSG_SIZE]u8 = undefined;
    const len = try builder.buildMessage(&buf, &long, "ZIX", 1, msg_type.Logon, &.{});
    _ = std.posix.system.write(fds[0], &buf, len);

    try std.testing.expectError(
        Error.ZixFix_Serve_CompIdTooLong,
        serveConn(testStream(fds[1]), std.testing.io, "ZIX", .{}),
    );
}

