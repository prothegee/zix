//! ZIX Tcp connection
//!
//! ### file: src/zix/tcp/connection.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Serves one accepted connection with its handler or frame loop, and holds
//! the socket helpers every dispatch model uses.
//!
//! ### note:
//!
//! The frame loop here is the blocking path of a framed server. It runs on
//! .ASYNC and .EPOLL. .URING has its own loop in dispatch/UringWorker.zig.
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
const builtin = @import("builtin");
const ConnArgs = @import("ConnArgs.zig");
const frame = @import("frame.zig");
const FrameFn = frame.FrameFn;
const RespSink = @import("RespSink.zig");
const peer_address = @import("../utils/peer_address.zig");

// --------------------------------------------------------- //
// Private:

/// Reader buffer size of the frame loop. It only sets how often the socket is
/// read, not the frame limit.
const FRAME_READ_BUF_SIZE: usize = 4 * 1024;

/// Reply staging size of the frame loop. A larger reply is written directly.
const FRAME_SEND_BUF_SIZE: usize = 4 * 1024;

/// Convert milliseconds into the timeval a socket timeout option takes.
fn msToTimeval(ms: u32) std.posix.timeval {
    return .{
        .sec = @intCast(ms / 1000),
        .usec = @intCast((ms % 1000) * 1000),
    };
}

/// Set one socket timeout option, best effort.
fn setTimeoutOpt(sock_fd: std.posix.socket_t, option: u32, ms: u32) void {
    const timeout = msToTimeval(ms);

    std.posix.setsockopt(
        sock_fd,
        std.posix.SOL.SOCKET,
        option,
        std.mem.asBytes(&timeout),
    ) catch |err| switch (err) {
        // Best effort: the connection is still served, only without this timeout.
        else => {},
    };
}

/// Send every reply at once instead of waiting for the acknowledgement of the last one.
///
/// Note:
/// - Without it a second small write waits for the peer, about 40 ms on Linux.
/// - Best effort: a socket without TCP_NODELAY still serves the connection.
/// - Not std.posix.setsockopt: it panics on EINVAL, which macOS returns when the
///   peer already closed.
fn setNoDelay(fd: std.posix.fd_t) void {
    // std.posix.TCP is void on the BSDs: TCP_NODELAY is 1 there.
    const nodelay: u32 = if (comptime std.posix.TCP != void) std.posix.TCP.NODELAY else 1;

    const enable: c_int = 1;
    const rc = std.posix.system.setsockopt(
        fd,
        std.posix.IPPROTO.TCP,
        nodelay,
        std.mem.asBytes(&enable),
        @sizeOf(c_int),
    );
    switch (std.posix.errno(rc)) {
        else => {},
    }
}

/// Milliseconds since start on the monotonic clock, 0 if it went backwards.
fn elapsedMs(io: std.Io, start: std.Io.Timestamp) u64 {
    const elapsed = start.untilNow(io, .awake).toMilliseconds();
    if (elapsed <= 0) return 0;

    return @intCast(elapsed);
}

/// Whether the next readFrame can finish without waiting for the peer.
fn frameBuffered(reader: *std.Io.Reader) bool {
    const buffered = reader.buffered();
    if (buffered.len < frame.FRAME_LEN_PREFIX) return false;

    const len = std.mem.readInt(u32, buffered[0..frame.FRAME_LEN_PREFIX], .big);

    return buffered.len - frame.FRAME_LEN_PREFIX >= len;
}

/// Call frame_fn with its replies staged in sink.
///
/// Note:
/// - The sink is installed for this call only, so no other code of this thread
///   writes into it.
fn callFrame(frame_fn: FrameFn, payload: []const u8, sink: *RespSink) void {
    frame.tl_resp_sink = sink;
    defer frame.tl_resp_sink = null;

    frame_fn(payload, sink.fd);
}

/// Read frames from stream and call frame_fn once per frame.
///
/// Note:
/// - The replies to frames that arrived together leave in one write. They are
///   always out before a read that may wait for the peer.
/// - Runs until the peer closes, a read fails, or a frame is empty or larger
///   than FRAME_MAX_PAYLOAD. The stream is closed on return.
fn serveFrames(stream: std.Io.net.Stream, io: std.Io, frame_fn: FrameFn) void {
    defer stream.close(io);

    const allocator = std.heap.smp_allocator;
    const payload_buf = allocator.alloc(u8, frame.FRAME_MAX_PAYLOAD) catch |err| switch (err) {
        // No memory for the payload buffer: drop this connection.
        error.OutOfMemory => return,
    };
    defer allocator.free(payload_buf);

    var read_buf: [FRAME_READ_BUF_SIZE]u8 = undefined;
    var stream_reader = stream.reader(io, &read_buf);

    var send_buf: [FRAME_SEND_BUF_SIZE]u8 = undefined;
    var sink: RespSink = .{
        .fd = stream.socket.handle,
        .buf = &send_buf,
    };
    defer sink.flush();

    while (!sink.failed) {
        if (!frameBuffered(&stream_reader.interface)) sink.flush();

        const payload = frame.readFrame(
            &stream_reader.interface,
            payload_buf,
        ) catch |err| switch (err) {
            // Peer closed, read failed, empty or too large frame: end the connection.
            else => return,
        };

        callFrame(frame_fn, payload, &sink);
    }
}

// --------------------------------------------------------- //
// Public:

/// Set the receive and send timeouts of one accepted connection, best effort.
///
/// Note:
/// - 0 leaves that timeout untouched (disabled). No-op on Windows.
///
/// Param:
/// sock_fd - std.posix.socket_t (the accepted connection)
/// recv_ms - u32 (SO_RCVTIMEO in milliseconds)
/// send_ms - u32 (SO_SNDTIMEO in milliseconds)
///
/// Return:
/// - void
pub fn applyConnTimeout(sock_fd: std.posix.socket_t, recv_ms: u32, send_ms: u32) void {
    if (comptime builtin.target.os.tag == .windows) return;

    if (recv_ms > 0) setTimeoutOpt(sock_fd, std.posix.SO.RCVTIMEO, recv_ms);

    if (send_ms > 0) setTimeoutOpt(sock_fd, std.posix.SO.SNDTIMEO, send_ms);
}

/// The peer of a connected socket as "1.2.3.4:5678", or "-" when it cannot
/// be read.
///
/// Param:
/// fd - std.posix.fd_t (connected socket)
/// buf - []u8 (peer_address.MAX_LEN is always enough)
///
/// Return:
/// - []const u8 (borrowed from buf, or "-")
pub fn getPeerAddr(fd: std.posix.fd_t, buf: []u8) []const u8 {
    return peer_address.endpoint(fd, buf);
}

/// Serve one accepted connection, then log it when args has a logger.
///
/// Note:
/// - frame_fn set: the frame loop serves the stream and closes it.
/// - handler set: the handler owns the stream and closes it.
/// - Neither set: the stream is closed unserved.
///
/// Param:
/// args - ConnArgs (the connection and its callback)
///
/// Return:
/// - void
pub fn dispatchConn(args: ConnArgs) void {
    var peer_buf: [peer_address.MAX_LEN]u8 = undefined;
    const peer = getPeerAddr(args.stream.socket.handle, &peer_buf);
    const start = std.Io.Timestamp.now(args.io, .awake);

    if (comptime builtin.target.os.tag != .windows) setNoDelay(args.stream.socket.handle);

    if (args.frame_fn) |frame_fn| {
        serveFrames(args.stream, args.io, frame_fn);
    } else if (args.handler) |handler| {
        handler(args.stream, args.io);
    } else {
        args.stream.close(args.io);
    }

    if (args.logger) |logger| logger.conn(peer, elapsedMs(args.io, start), null);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const Logger = @import("../logger/Logger.zig");
const socket_pair = @import("../utils/socket/pair.zig");

const linux_only = builtin.target.os.tag == .linux;
const posix_only = builtin.target.os.tag != .windows;

/// One dispatchConn running on a thread, and the client end of its socket pair.
const TestServed = struct {
    client: std.Io.net.Stream,
    thread: std.Thread,
};

/// Calls seen by testHandler, shared with the serving thread.
var test_handler_calls = std.atomic.Value(u32).init(0);

fn testHandler(stream: std.Io.net.Stream, io: std.Io) void {
    _ = test_handler_calls.fetchAdd(1, .acq_rel);
    stream.close(io);
}

/// Reply to every frame with the same payload.
fn testEchoFrame(payload: []const u8, fd: std.posix.fd_t) void {
    frame.frameRespond(fd, payload) catch |err| switch (err) {
        // The test client reads the reply, a failure shows up there.
        else => {},
    };
}

fn testStream(fd: std.posix.fd_t) std.Io.net.Stream {
    return .{
        .socket = .{
            .handle = fd,
            .address = .{ .ip4 = .loopback(0) },
        },
    };
}

/// Read one socket timeout option back from the kernel.
fn testReadTimeout(sock_fd: std.posix.fd_t, option: u32) !std.posix.timeval {
    var timeout: std.posix.timeval = undefined;
    var opt_len: std.posix.socklen_t = @sizeOf(std.posix.timeval);

    const rc = std.os.linux.getsockopt(
        sock_fd,
        std.posix.SOL.SOCKET,
        option,
        @ptrCast(&timeout),
        &opt_len,
    );
    if (std.posix.errno(rc) != .SUCCESS) return error.TestGetSockOptFailed;

    return timeout;
}

/// Open a socket pair, return one end and close the other.
fn testSocket() !std.posix.fd_t {
    var fds: [2]std.posix.fd_t = undefined;
    try socket_pair.open(std.testing.io, &fds);
    _ = std.posix.system.close(fds[1]);

    return fds[0];
}

/// Run dispatchConn on one end of a socket pair, return the client end.
fn testDispatch(args_template: ConnArgs) !TestServed {
    var fds: [2]std.posix.fd_t = undefined;
    try socket_pair.open(std.testing.io, &fds);

    var args = args_template;
    args.stream = testStream(fds[1]);

    const thread = try std.Thread.spawn(.{}, dispatchConn, .{args});

    return .{
        .client = testStream(fds[0]),
        .thread = thread,
    };
}

/// Read until EOF, return whether the peer closed without sending data.
fn testReadsEof(client: std.Io.net.Stream) bool {
    var byte: [1]u8 = undefined;
    const rc = std.posix.system.read(client.socket.handle, &byte, 1);

    return std.posix.errno(rc) == .SUCCESS and rc == 0;
}

/// Send one frame from client and read the reply.
fn testFrameRoundtrip(client: std.Io.net.Stream, payload: []const u8, out: []u8) ![]u8 {
    var write_buf: [64]u8 = undefined;
    var stream_writer = client.writer(std.testing.io, &write_buf);
    try frame.writeFrame(&stream_writer.interface, payload);

    var read_buf: [64]u8 = undefined;
    var stream_reader = client.reader(std.testing.io, &read_buf);

    return frame.readFrame(&stream_reader.interface, out);
}

fn testArgs() ConnArgs {
    return .{
        .io = std.testing.io,
        .stream = testStream(-1),
    };
}

test "zix tcp: connection, msToTimeval splits seconds and microseconds" {
    const timeout = msToTimeval(2500);

    try std.testing.expectEqual(@as(@TypeOf(timeout.sec), 2), timeout.sec);
    try std.testing.expectEqual(@as(@TypeOf(timeout.usec), 500_000), timeout.usec);
}

test "zix tcp: connection, msToTimeval below one second has zero seconds" {
    const timeout = msToTimeval(1);

    try std.testing.expectEqual(@as(@TypeOf(timeout.sec), 0), timeout.sec);
    try std.testing.expectEqual(@as(@TypeOf(timeout.usec), 1000), timeout.usec);
}

test "zix tcp: connection, msToTimeval accepts the u32 max" {
    const timeout = msToTimeval(std.math.maxInt(u32));

    try std.testing.expectEqual(@as(@TypeOf(timeout.sec), 4_294_967), timeout.sec);
    try std.testing.expectEqual(@as(@TypeOf(timeout.usec), 295_000), timeout.usec);
}

test "zix tcp: connection, elapsedMs from now is small" {
    const start = std.Io.Timestamp.now(std.testing.io, .awake);

    try std.testing.expect(elapsedMs(std.testing.io, start) < 1000);
}

test "zix tcp: connection, elapsedMs from a future start is 0" {
    const now = std.Io.Timestamp.now(std.testing.io, .awake);
    const future = now.addDuration(.fromSeconds(60));

    try std.testing.expectEqual(@as(u64, 0), elapsedMs(std.testing.io, future));
}

test "zix tcp: connection, applyConnTimeout zero ms is a no-op" {
    if (comptime !linux_only) return error.SkipZigTest;

    const sock_fd = try testSocket();
    defer _ = std.posix.system.close(sock_fd);

    applyConnTimeout(sock_fd, 0, 0);

    const recv_tv = try testReadTimeout(sock_fd, std.posix.SO.RCVTIMEO);
    const send_tv = try testReadTimeout(sock_fd, std.posix.SO.SNDTIMEO);

    try std.testing.expectEqual(@as(@TypeOf(recv_tv.sec), 0), recv_tv.sec);
    try std.testing.expectEqual(@as(@TypeOf(recv_tv.usec), 0), recv_tv.usec);
    try std.testing.expectEqual(@as(@TypeOf(send_tv.sec), 0), send_tv.sec);
    try std.testing.expectEqual(@as(@TypeOf(send_tv.usec), 0), send_tv.usec);
}

test "zix tcp: connection, applyConnTimeout sets SO_RCVTIMEO" {
    if (comptime !linux_only) return error.SkipZigTest;

    const sock_fd = try testSocket();
    defer _ = std.posix.system.close(sock_fd);

    applyConnTimeout(sock_fd, 2500, 0);

    const recv_tv = try testReadTimeout(sock_fd, std.posix.SO.RCVTIMEO);

    try std.testing.expectEqual(@as(@TypeOf(recv_tv.sec), 2), recv_tv.sec);
    try std.testing.expectEqual(@as(@TypeOf(recv_tv.usec), 500_000), recv_tv.usec);
}

test "zix tcp: connection, applyConnTimeout sets SO_SNDTIMEO" {
    if (comptime !linux_only) return error.SkipZigTest;

    const sock_fd = try testSocket();
    defer _ = std.posix.system.close(sock_fd);

    applyConnTimeout(sock_fd, 0, 1000);

    const send_tv = try testReadTimeout(sock_fd, std.posix.SO.SNDTIMEO);

    try std.testing.expectEqual(@as(@TypeOf(send_tv.sec), 1), send_tv.sec);
    try std.testing.expectEqual(@as(@TypeOf(send_tv.usec), 0), send_tv.usec);
}

test "zix tcp: connection, applyConnTimeout recv only leaves SO_SNDTIMEO disabled" {
    if (comptime !linux_only) return error.SkipZigTest;

    const sock_fd = try testSocket();
    defer _ = std.posix.system.close(sock_fd);

    applyConnTimeout(sock_fd, 750, 0);

    const send_tv = try testReadTimeout(sock_fd, std.posix.SO.SNDTIMEO);

    try std.testing.expectEqual(@as(@TypeOf(send_tv.sec), 0), send_tv.sec);
    try std.testing.expectEqual(@as(@TypeOf(send_tv.usec), 0), send_tv.usec);
}

test "zix tcp: connection, getPeerAddr on a bad fd is unknown" {
    var buf: [peer_address.MAX_LEN]u8 = undefined;

    try std.testing.expectEqualStrings(peer_address.UNKNOWN, getPeerAddr(-1, &buf));
}

test "zix tcp: connection, getPeerAddr on a loopback socket names the peer" {
    if (comptime !posix_only) return error.SkipZigTest;

    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var server = try address.listen(std.testing.io, .{});
    defer server.deinit(std.testing.io);

    const client = try server.socket.address.connect(std.testing.io, .{
        .mode = .stream,
    });
    defer client.close(std.testing.io);

    var buf: [peer_address.MAX_LEN]u8 = undefined;
    const peer = getPeerAddr(client.socket.handle, &buf);

    try std.testing.expect(std.mem.startsWith(u8, peer, "127.0.0.1:"));
}

test "zix tcp: connection, dispatchConn runs the handler" {
    if (comptime !posix_only) return error.SkipZigTest;

    const before = test_handler_calls.load(.acquire);

    var args = testArgs();
    args.handler = testHandler;

    const served = try testDispatch(args);
    served.thread.join();
    defer served.client.close(std.testing.io);

    try std.testing.expectEqual(before + 1, test_handler_calls.load(.acquire));
    try std.testing.expect(testReadsEof(served.client));
}

test "zix tcp: connection, dispatchConn routes frames to frame_fn" {
    if (comptime !posix_only) return error.SkipZigTest;

    var args = testArgs();
    args.frame_fn = testEchoFrame;

    const served = try testDispatch(args);

    var out: [16]u8 = undefined;
    const reply = try testFrameRoundtrip(served.client, "ping", &out);

    served.client.close(std.testing.io);
    served.thread.join();

    try std.testing.expectEqualStrings("ping", reply);
}

test "zix tcp: connection, setNoDelay turns the option on" {
    if (comptime !linux_only) return error.SkipZigTest;

    const linux = std.os.linux;
    const rc = linux.socket(linux.AF.INET, linux.SOCK.STREAM, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    const fd: std.posix.fd_t = @intCast(rc);
    defer _ = linux.close(fd);

    setNoDelay(fd);

    var value: c_int = 0;
    var len: linux.socklen_t = @sizeOf(c_int);
    const got = linux.getsockopt(
        fd,
        linux.IPPROTO.TCP,
        linux.TCP.NODELAY,
        std.mem.asBytes(&value),
        &len,
    );
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(got));
    try std.testing.expect(value != 0);
}

test "zix tcp: connection, setNoDelay on a bad fd is ignored" {
    if (comptime !posix_only) return error.SkipZigTest;

    setNoDelay(-1);
}

test "zix tcp: connection, frameBuffered is true for one whole frame" {
    var reader = std.Io.Reader.fixed(&.{ 0, 0, 0, 2, 'h', 'i' });

    try std.testing.expect(frameBuffered(&reader));
}

test "zix tcp: connection, frameBuffered is false for a partial frame" {
    var no_bytes = std.Io.Reader.fixed(&.{});
    var part_prefix = std.Io.Reader.fixed(&.{ 0, 0, 0 });
    var part_payload = std.Io.Reader.fixed(&.{ 0, 0, 0, 2, 'h' });

    try std.testing.expect(!frameBuffered(&no_bytes));
    try std.testing.expect(!frameBuffered(&part_prefix));
    try std.testing.expect(!frameBuffered(&part_payload));
}

test "zix tcp: connection, frameBuffered with the u32 max length is false" {
    var reader = std.Io.Reader.fixed(&.{ 0xff, 0xff, 0xff, 0xff, 'x' });

    try std.testing.expect(!frameBuffered(&reader));
}

test "zix tcp: connection, frame loop answers a batch in order" {
    if (comptime !posix_only) return error.SkipZigTest;

    var args = testArgs();
    args.frame_fn = testEchoFrame;

    const served = try testDispatch(args);

    const batch = "\x00\x00\x00\x01a" ++ "\x00\x00\x00\x02bb" ++ "\x00\x00\x00\x03ccc";
    try frame.writeAllDirectFD(served.client.socket.handle, batch);

    var read_buf: [64]u8 = undefined;
    var stream_reader = served.client.reader(std.testing.io, &read_buf);
    var got: [batch.len]u8 = undefined;
    try stream_reader.interface.readSliceAll(&got);

    served.client.close(std.testing.io);
    served.thread.join();

    try std.testing.expectEqualStrings(batch, &got);
}

test "zix tcp: connection, frame loop answers before it waits for the rest of a frame" {
    if (comptime !posix_only) return error.SkipZigTest;

    var args = testArgs();
    args.frame_fn = testEchoFrame;

    const served = try testDispatch(args);

    // One whole frame, then a prefix whose payload never comes.
    try frame.writeAllDirectFD(served.client.socket.handle, "\x00\x00\x00\x01a\x00\x00\x00\x05");

    var read_buf: [16]u8 = undefined;
    var stream_reader = served.client.reader(std.testing.io, &read_buf);
    var out: [8]u8 = undefined;
    const reply = try frame.readFrame(&stream_reader.interface, &out);

    served.client.close(std.testing.io);
    served.thread.join();

    try std.testing.expectEqualStrings("a", reply);
}

test "zix tcp: connection, frame loop sends a reply larger than the staging buffer" {
    if (comptime !posix_only) return error.SkipZigTest;

    var args = testArgs();
    args.frame_fn = testEchoFrame;

    const served = try testDispatch(args);

    const payload: [FRAME_SEND_BUF_SIZE + 1]u8 = @splat('z');
    var out: [FRAME_SEND_BUF_SIZE + 1]u8 = undefined;
    const reply = try testFrameRoundtrip(served.client, &payload, &out);

    served.client.close(std.testing.io);
    served.thread.join();

    try std.testing.expectEqualStrings(&payload, reply);
}

test "zix tcp: connection, dispatchConn prefers frame_fn when both are set" {
    if (comptime !posix_only) return error.SkipZigTest;

    const before = test_handler_calls.load(.acquire);

    var args = testArgs();
    args.handler = testHandler;
    args.frame_fn = testEchoFrame;

    const served = try testDispatch(args);

    var out: [16]u8 = undefined;
    const reply = try testFrameRoundtrip(served.client, "both", &out);

    served.client.close(std.testing.io);
    served.thread.join();

    try std.testing.expectEqualStrings("both", reply);
    try std.testing.expectEqual(before, test_handler_calls.load(.acquire));
}

test "zix tcp: connection, dispatchConn frame loop closes on an empty frame" {
    if (comptime !posix_only) return error.SkipZigTest;

    var args = testArgs();
    args.frame_fn = testEchoFrame;

    const served = try testDispatch(args);
    defer served.client.close(std.testing.io);

    var write_buf: [8]u8 = undefined;
    var stream_writer = served.client.writer(std.testing.io, &write_buf);
    try stream_writer.interface.writeAll(&.{ 0, 0, 0, 0 });
    try stream_writer.interface.flush();

    served.thread.join();

    try std.testing.expect(testReadsEof(served.client));
}

test "zix tcp: connection, dispatchConn without a callback closes the stream" {
    if (comptime !posix_only) return error.SkipZigTest;

    const served = try testDispatch(testArgs());
    served.thread.join();
    defer served.client.close(std.testing.io);

    try std.testing.expect(testReadsEof(served.client));
}

test "zix tcp: connection, dispatchConn logs the closed connection" {
    if (comptime !posix_only) return error.SkipZigTest;

    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    var capture = try tmp.dir.createFile(std.testing.io, "capture.log", .{});
    defer capture.close(std.testing.io);

    var logger = try Logger.init(std.testing.allocator, .{
        .console = .ALWAYS,
        .console_min_level = .DEBUG,
        .console_fd = capture.handle,
    });
    defer logger.deinit();

    var args = testArgs();
    args.handler = testHandler;
    args.logger = &logger;

    const served = try testDispatch(args);
    served.thread.join();
    served.client.close(std.testing.io);
    logger.flush();

    const content = try tmp.dir.readFileAlloc(
        std.testing.io,
        "capture.log",
        std.testing.allocator,
        .limited(64 * 1024),
    );
    defer std.testing.allocator.free(content);

    try std.testing.expect(std.mem.indexOf(u8, content, "[tcp:conn] - dur=") != null);
}

