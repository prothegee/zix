//! ZIX Tcp handler
//!
//! ### file: src/zix/tcp/handler.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The TCP connection handler contract (HandlerFn) and the built-in
//! echoHandler.
//!
//! ### note:
//!
//! echoHandler keeps its own 4 KiB payload cap, independent of
//! Config.max_recv_buf. A zero-length or larger frame closes the connection.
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
const frame = @import("frame.zig");

// --------------------------------------------------------- //
// Private:

/// Largest payload echoHandler accepts. A larger frame closes the connection.
const ECHO_PAYLOAD_SIZE: usize = 4 * 1024;

/// Reader and writer buffer size: one whole frame with its length prefix.
const ECHO_IO_BUF_SIZE: usize = ECHO_PAYLOAD_SIZE + frame.FRAME_LEN_PREFIX;

// --------------------------------------------------------- //
// Public:

/// Connection handler contract. The server calls it once per accepted
/// connection. The handler owns the stream and must close it before it
/// returns.
pub const HandlerFn = *const fn (stream: std.Io.net.Stream, io: std.Io) void;

/// Built-in handler: reads length-prefixed frames and writes each one back.
///
/// Note:
/// - Runs until the peer closes, a read or write fails, or a frame is empty
///   or larger than ECHO_PAYLOAD_SIZE. The stream is closed on return.
///
/// Param:
/// stream - std.Io.net.Stream (accepted connection, owned by this handler)
/// io - std.Io (io backend of the server)
///
/// Return:
/// - void
pub fn echoHandler(stream: std.Io.net.Stream, io: std.Io) void {
    defer stream.close(io);

    var read_buf: [ECHO_IO_BUF_SIZE]u8 = undefined;
    var write_buf: [ECHO_IO_BUF_SIZE]u8 = undefined;
    var payload_buf: [ECHO_PAYLOAD_SIZE]u8 = undefined;

    var stream_reader = stream.reader(io, &read_buf);
    var stream_writer = stream.writer(io, &write_buf);

    while (true) {
        const payload = frame.readFrame(
            &stream_reader.interface,
            &payload_buf,
        ) catch |err| switch (err) {
            // Peer closed, read failed, empty or too large frame: end the connection.
            else => return,
        };

        frame.writeFrame(&stream_writer.interface, payload) catch |err| switch (err) {
            // Peer gone or write failed: end the connection.
            else => return,
        };
    }
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const builtin = @import("builtin");
const socket_pair = @import("../utils/socket/pair.zig");

const posix_only = builtin.target.os.tag != .windows;

const TestEcho = struct {
    client: std.Io.net.Stream,
    thread: std.Thread,
};

fn testStream(fd: std.posix.fd_t) std.Io.net.Stream {
    return .{
        .socket = .{
            .handle = fd,
            .address = .{ .ip4 = .loopback(0) },
        },
    };
}

/// Start echoHandler on one end of a socket pair. The handler closes its end,
/// the caller closes the client end after join.
fn testStartEcho() !TestEcho {
    var fds: [2]std.posix.fd_t = undefined;
    try socket_pair.open(std.testing.io, &fds);

    const thread = try std.Thread.spawn(.{}, echoHandler, .{
        testStream(fds[1]),
        std.testing.io,
    });

    return .{
        .client = testStream(fds[0]),
        .thread = thread,
    };
}

fn testStopEcho(echo: TestEcho) void {
    echo.client.close(std.testing.io);
    echo.thread.join();
}

/// Send one frame and read the echo into out.
fn testRoundtrip(client: std.Io.net.Stream, payload: []const u8, out: []u8) ![]u8 {
    var write_buf: [ECHO_IO_BUF_SIZE]u8 = undefined;
    var stream_writer = client.writer(std.testing.io, &write_buf);
    try frame.writeFrame(&stream_writer.interface, payload);

    var read_buf: [ECHO_IO_BUF_SIZE]u8 = undefined;
    var stream_reader = client.reader(std.testing.io, &read_buf);

    return frame.readFrame(&stream_reader.interface, out);
}

/// Send one frame and expect the handler to close the connection.
fn testExpectClose(client: std.Io.net.Stream, payload: []const u8) !void {
    var out: [ECHO_PAYLOAD_SIZE + 1]u8 = undefined;

    const result = testRoundtrip(client, payload, &out);

    // Unread bytes at close can surface as a reset instead of a clean EOF.
    if (result) |_| {
        return error.TestExpectedClose;
    } else |err| switch (err) {
        error.ZixTcp_Frame_Closed,
        error.ZixTcp_Frame_ReadFailed,
        => {},
        else => return err,
    }
}

test "zix tcp: handler, echoHandler matches HandlerFn" {
    const handler: HandlerFn = echoHandler;

    try std.testing.expect(handler == &echoHandler);
}

test "zix tcp: handler, ECHO_PAYLOAD_SIZE is 4 KiB" {
    try std.testing.expectEqual(@as(usize, 4 * 1024), ECHO_PAYLOAD_SIZE);
}

test "zix tcp: handler, ECHO_IO_BUF_SIZE holds one whole frame" {
    try std.testing.expectEqual(@as(usize, 4 * 1024 + 4), ECHO_IO_BUF_SIZE);
}

test "zix tcp: handler, echoHandler echoes one frame" {
    if (comptime !posix_only) return error.SkipZigTest;

    const echo = try testStartEcho();
    defer testStopEcho(echo);

    var out: [64]u8 = undefined;

    try std.testing.expectEqualStrings("hello", try testRoundtrip(echo.client, "hello", &out));
}

test "zix tcp: handler, echoHandler echoes frames in order" {
    if (comptime !posix_only) return error.SkipZigTest;

    const echo = try testStartEcho();
    defer testStopEcho(echo);

    var out: [64]u8 = undefined;

    try std.testing.expectEqualStrings("one", try testRoundtrip(echo.client, "one", &out));
    try std.testing.expectEqualStrings("two", try testRoundtrip(echo.client, "two", &out));
}

test "zix tcp: handler, echoHandler echoes a payload at ECHO_PAYLOAD_SIZE" {
    if (comptime !posix_only) return error.SkipZigTest;

    const echo = try testStartEcho();
    defer testStopEcho(echo);

    const payload: [ECHO_PAYLOAD_SIZE]u8 = @splat('z');
    var out: [ECHO_PAYLOAD_SIZE]u8 = undefined;

    const reply = try testRoundtrip(echo.client, &payload, &out);

    try std.testing.expectEqualSlices(u8, &payload, reply);
}

test "zix tcp: handler, echoHandler closes past ECHO_PAYLOAD_SIZE" {
    if (comptime !posix_only) return error.SkipZigTest;

    const echo = try testStartEcho();
    defer testStopEcho(echo);

    const payload: [ECHO_PAYLOAD_SIZE + 1]u8 = @splat('z');

    try testExpectClose(echo.client, &payload);
}

test "zix tcp: handler, echoHandler closes on an empty frame" {
    if (comptime !posix_only) return error.SkipZigTest;

    const echo = try testStartEcho();
    defer testStopEcho(echo);

    try testExpectClose(echo.client, "");
}

test "zix tcp: handler, echoHandler returns when the peer closes first" {
    if (comptime !posix_only) return error.SkipZigTest;

    const echo = try testStartEcho();

    testStopEcho(echo);
}

test "zix tcp: handler, echoHandler returns on a truncated prefix" {
    if (comptime !posix_only) return error.SkipZigTest;

    const echo = try testStartEcho();
    defer testStopEcho(echo);

    var write_buf: [8]u8 = undefined;
    var stream_writer = echo.client.writer(std.testing.io, &write_buf);
    try stream_writer.interface.writeAll(&.{ 0, 0 });
    try stream_writer.interface.flush();
}

