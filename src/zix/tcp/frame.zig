//! ZIX Tcp frame
//!
//! ### file: src/zix/tcp/frame.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The TCP frame wire format: [u32 payload_len, big-endian][payload bytes].
//! Reads and writes frames, and holds the FrameFn reply helpers.
//!
//! ### note:
//!
//! writeAllFD and frameRespond go into tl_resp_sink when one is installed for
//! the thread and the fd, otherwise straight to the fd.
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
const RespSink = @import("RespSink.zig");

// --------------------------------------------------------- //
// Private:

fn readExact(reader: *std.Io.Reader, buf: []u8) Error!void {
    reader.readSliceAll(buf) catch |err| switch (err) {
        error.EndOfStream => return Error.ZixTcp_Frame_Closed,
        error.ReadFailed => return Error.ZixTcp_Frame_ReadFailed,
    };
}

fn writeBytes(writer: *std.Io.Writer, bytes: []const u8) Error!void {
    writer.writeAll(bytes) catch |err| switch (err) {
        error.WriteFailed => return Error.ZixTcp_Frame_WriteFailed,
    };
}

// --------------------------------------------------------- //
// Public:

/// Per-frame callback for the framed server. Called once per frame with the
/// payload and the connection fd. It does not own the connection, it only
/// replies through frameRespond or writeAllFD.
pub const FrameFn = *const fn (payload: []const u8, fd: std.posix.fd_t) void;

/// Size of the length prefix in bytes.
pub const FRAME_LEN_PREFIX: usize = 4;

/// Largest payload the framed server accepts. A larger frame closes the
/// connection.
pub const FRAME_MAX_PAYLOAD: usize = 1 << 20;

pub const Error = error {
    /// The peer closed before a whole frame arrived
    ZixTcp_Frame_Closed,
    /// Reading from the stream failed
    ZixTcp_Frame_ReadFailed,
    /// Writing to the stream failed
    ZixTcp_Frame_WriteFailed,
    /// Writing to the fd failed or wrote nothing
    ZixTcp_Frame_BrokenPipe,
    /// The frame declares a zero-length payload
    ZixTcp_Frame_Empty,
    /// The payload does not fit the buffer or the u32 length prefix
    ZixTcp_Frame_TooLarge,
};

/// Coalescing sink of the current thread. Set by the frame loops of every
/// dispatch model around the FrameFn calls, null everywhere else.
pub threadlocal var tl_resp_sink: ?*RespSink = null;

/// Read one frame into buf.
///
/// Param:
/// reader - *std.Io.Reader (stream reader)
/// buf - []u8 (payload destination, its length is the payload cap)
///
/// Return:
/// - []u8 (the payload, a slice of buf)
/// - Error.ZixTcp_Frame_Closed when the peer closes mid frame
/// - Error.ZixTcp_Frame_ReadFailed when the read fails
/// - Error.ZixTcp_Frame_Empty when the length is 0
/// - Error.ZixTcp_Frame_TooLarge when the length is larger than buf
pub fn readFrame(reader: *std.Io.Reader, buf: []u8) Error![]u8 {
    var prefix: [FRAME_LEN_PREFIX]u8 = undefined;
    try readExact(reader, &prefix);

    const len = std.mem.readInt(u32, &prefix, .big);
    if (len == 0) return Error.ZixTcp_Frame_Empty;

    if (len > buf.len) return Error.ZixTcp_Frame_TooLarge;

    try readExact(reader, buf[0..len]);

    return buf[0..len];
}

/// Write one frame and flush it.
///
/// Param:
/// writer - *std.Io.Writer (stream writer)
/// payload - []const u8 (frame payload)
///
/// Return:
/// - void
/// - Error.ZixTcp_Frame_TooLarge when payload does not fit the u32 prefix
/// - Error.ZixTcp_Frame_WriteFailed when the write or flush fails
pub fn writeFrame(writer: *std.Io.Writer, payload: []const u8) Error!void {
    if (payload.len > std.math.maxInt(u32)) return Error.ZixTcp_Frame_TooLarge;

    var prefix: [FRAME_LEN_PREFIX]u8 = undefined;
    std.mem.writeInt(u32, &prefix, @intCast(payload.len), .big);

    try writeBytes(writer, &prefix);
    try writeBytes(writer, payload);

    writer.flush() catch |err| switch (err) {
        error.WriteFailed => return Error.ZixTcp_Frame_WriteFailed,
    };
}

/// Write all of data straight to fd, bypassing tl_resp_sink.
///
/// Param:
/// fd - std.posix.fd_t (connection fd)
/// data - []const u8 (bytes to write)
///
/// Return:
/// - void
/// - Error.ZixTcp_Frame_BrokenPipe when a write fails or writes nothing
pub fn writeAllDirectFD(fd: std.posix.fd_t, data: []const u8) Error!void {
    var remaining = data;
    while (remaining.len > 0) {
        const rc = std.posix.system.write(fd, remaining.ptr, remaining.len);
        switch (std.posix.errno(rc)) {
            .SUCCESS => {
                const written: usize = @intCast(rc);
                if (written == 0) return Error.ZixTcp_Frame_BrokenPipe;

                remaining = remaining[written..];
            },
            .INTR => continue,
            else => return Error.ZixTcp_Frame_BrokenPipe,
        }
    }
}

/// Write data to the connection: into tl_resp_sink when one is installed for fd,
/// otherwise straight to fd.
///
/// Note:
/// - A FrameFn may write to another connection. Those bytes skip the sink, which
///   belongs to the connection being served.
///
/// Param:
/// fd - std.posix.fd_t (connection fd)
/// data - []const u8 (bytes to write)
///
/// Return:
/// - void
/// - Error.ZixTcp_Frame_BrokenPipe when the write fails
pub fn writeAllFD(fd: std.posix.fd_t, data: []const u8) Error!void {
    const sink = tl_resp_sink orelse return writeAllDirectFD(fd, data);
    if (sink.fd != fd) return writeAllDirectFD(fd, data);

    sink.append(data);

    if (sink.failed) return Error.ZixTcp_Frame_BrokenPipe;
}

/// Send one frame as a FrameFn reply: the length prefix, then the payload.
///
/// Param:
/// fd - std.posix.fd_t (connection fd, as passed to the FrameFn)
/// payload - []const u8 (reply payload)
///
/// Return:
/// - void
/// - Error.ZixTcp_Frame_TooLarge when payload does not fit the u32 prefix
/// - Error.ZixTcp_Frame_BrokenPipe when the write fails
pub fn frameRespond(fd: std.posix.fd_t, payload: []const u8) Error!void {
    if (payload.len > std.math.maxInt(u32)) return Error.ZixTcp_Frame_TooLarge;

    var prefix: [FRAME_LEN_PREFIX]u8 = undefined;
    std.mem.writeInt(u32, &prefix, @intCast(payload.len), .big);

    try writeAllFD(fd, &prefix);
    try writeAllFD(fd, payload);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const builtin = @import("builtin");
const socket_pair = @import("../utils/socket/pair.zig");

const posix_only = builtin.target.os.tag != .windows;

fn testPair() ![2]std.posix.fd_t {
    var fds: [2]std.posix.fd_t = undefined;
    try socket_pair.open(std.testing.io, &fds);

    return fds;
}

fn testClose(fds: [2]std.posix.fd_t) void {
    _ = std.posix.system.close(fds[0]);
    _ = std.posix.system.close(fds[1]);
}

/// Read exactly out.len bytes from fd.
fn testReadAll(fd: std.posix.fd_t, out: []u8) !void {
    var filled: usize = 0;
    while (filled < out.len) {
        const rc = std.posix.system.read(fd, out[filled..].ptr, out.len - filled);
        if (std.posix.errno(rc) != .SUCCESS) return error.TestReadFailed;

        const got: usize = @intCast(rc);
        if (got == 0) return error.TestClosed;

        filled += got;
    }
}

/// A fixed reader over bytes, for the readFrame tests.
fn testReader(bytes: []const u8) std.Io.Reader {
    return .fixed(bytes);
}

/// A slice with a length past the u32 max, never dereferenced.
fn testOversizeSlice() []const u8 {
    const base: [*]const u8 = @ptrFromInt(4096);

    return base[0 .. @as(usize, std.math.maxInt(u32)) + 1];
}

test "zix tcp: frame, FRAME_LEN_PREFIX is 4" {
    try std.testing.expectEqual(@as(usize, 4), FRAME_LEN_PREFIX);
}

test "zix tcp: frame, FRAME_MAX_PAYLOAD is 1 MiB" {
    try std.testing.expectEqual(@as(usize, 1024 * 1024), FRAME_MAX_PAYLOAD);
}

test "zix tcp: frame, readFrame reads one payload" {
    var reader = testReader(&.{ 0, 0, 0, 2, 'h', 'i' });
    var buf: [8]u8 = undefined;

    try std.testing.expectEqualStrings("hi", try readFrame(&reader, &buf));
}

test "zix tcp: frame, readFrame reads frames in order" {
    var reader = testReader(&.{ 0, 0, 0, 1, 'a', 0, 0, 0, 1, 'b' });
    var buf: [8]u8 = undefined;

    try std.testing.expectEqualStrings("a", try readFrame(&reader, &buf));
    try std.testing.expectEqualStrings("b", try readFrame(&reader, &buf));
}

test "zix tcp: frame, readFrame zero length is Empty" {
    var reader = testReader(&.{ 0, 0, 0, 0 });
    var buf: [8]u8 = undefined;

    try std.testing.expectError(Error.ZixTcp_Frame_Empty, readFrame(&reader, &buf));
}

test "zix tcp: frame, readFrame past the buffer is TooLarge" {
    var reader = testReader(&.{ 0, 0, 0, 9, 'x' });
    var buf: [8]u8 = undefined;

    try std.testing.expectError(Error.ZixTcp_Frame_TooLarge, readFrame(&reader, &buf));
}

test "zix tcp: frame, readFrame accepts a payload equal to the buffer" {
    var reader = testReader(&.{ 0, 0, 0, 2, 'o', 'k' });
    var buf: [2]u8 = undefined;

    try std.testing.expectEqualStrings("ok", try readFrame(&reader, &buf));
}

test "zix tcp: frame, readFrame truncated prefix is Closed" {
    var reader = testReader(&.{ 0, 0 });
    var buf: [8]u8 = undefined;

    try std.testing.expectError(Error.ZixTcp_Frame_Closed, readFrame(&reader, &buf));
}

test "zix tcp: frame, readFrame truncated payload is Closed" {
    var reader = testReader(&.{ 0, 0, 0, 3, 'a' });
    var buf: [8]u8 = undefined;

    try std.testing.expectError(Error.ZixTcp_Frame_Closed, readFrame(&reader, &buf));
}

test "zix tcp: frame, writeFrame writes the prefix and payload" {
    var out: [16]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&out);

    try writeFrame(&writer, "hey");

    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 3, 'h', 'e', 'y' }, writer.buffered());
}

test "zix tcp: frame, writeFrame writes an empty payload as a bare prefix" {
    var out: [16]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&out);

    try writeFrame(&writer, "");

    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0 }, writer.buffered());
}

test "zix tcp: frame, writeFrame without room is WriteFailed" {
    var out: [5]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&out);

    try std.testing.expectError(Error.ZixTcp_Frame_WriteFailed, writeFrame(&writer, "hey"));
}

test "zix tcp: frame, writeFrame past the u32 max is TooLarge" {
    var out: [8]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&out);

    try std.testing.expectError(
        Error.ZixTcp_Frame_TooLarge,
        writeFrame(&writer, testOversizeSlice()),
    );
}

test "zix tcp: frame, writeAllDirectFD writes all bytes" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer testClose(fds);

    try writeAllDirectFD(fds[0], "direct");

    var out: [6]u8 = undefined;
    try testReadAll(fds[1], &out);

    try std.testing.expectEqualStrings("direct", &out);
}

test "zix tcp: frame, writeAllDirectFD with no bytes is a no-op" {
    try writeAllDirectFD(-1, "");
}

test "zix tcp: frame, writeAllDirectFD on a bad fd is BrokenPipe" {
    if (comptime !posix_only) return error.SkipZigTest;

    try std.testing.expectError(Error.ZixTcp_Frame_BrokenPipe, writeAllDirectFD(-1, "x"));
}

test "zix tcp: frame, frameRespond writes the prefix and payload" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer testClose(fds);

    try frameRespond(fds[0], "pong");

    var out: [8]u8 = undefined;
    try testReadAll(fds[1], &out);

    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 4, 'p', 'o', 'n', 'g' }, &out);
}

test "zix tcp: frame, frameRespond on a bad fd is BrokenPipe" {
    if (comptime !posix_only) return error.SkipZigTest;

    try std.testing.expectError(Error.ZixTcp_Frame_BrokenPipe, frameRespond(-1, "x"));
}

test "zix tcp: frame, frameRespond past the u32 max is TooLarge" {
    try std.testing.expectError(
        Error.ZixTcp_Frame_TooLarge,
        frameRespond(-1, testOversizeSlice()),
    );
}

test "zix tcp: frame, writeAllFD stages into the installed sink" {
    var buf: [16]u8 = undefined;
    var sink: RespSink = .{
        .fd = -1,
        .buf = &buf,
    };

    tl_resp_sink = &sink;
    defer tl_resp_sink = null;

    try writeAllFD(-1, "abc");

    try std.testing.expectEqualStrings("abc", sink.buf[0..sink.len]);
}

test "zix tcp: frame, writeAllFD to another fd skips the sink" {
    if (comptime !posix_only) return error.SkipZigTest;

    var fds: [2]std.posix.fd_t = undefined;
    try @import("../utils/socket/pair.zig").open(std.testing.io, &fds);
    defer _ = std.posix.system.close(fds[0]);
    defer _ = std.posix.system.close(fds[1]);

    var buf: [16]u8 = undefined;
    var sink: RespSink = .{
        .fd = -1,
        .buf = &buf,
    };

    tl_resp_sink = &sink;
    defer tl_resp_sink = null;

    try writeAllFD(fds[0], "peer");

    var got: [8]u8 = undefined;
    const count = try std.posix.read(fds[1], &got);

    try std.testing.expectEqualStrings("peer", got[0..count]);
    try std.testing.expectEqual(@as(usize, 0), sink.len);
}

test "zix tcp: frame, frameRespond coalesces into the installed sink" {
    var buf: [16]u8 = undefined;
    var sink: RespSink = .{
        .fd = -1,
        .buf = &buf,
    };

    tl_resp_sink = &sink;
    defer tl_resp_sink = null;

    try frameRespond(-1, "ok");

    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 2, 'o', 'k' }, sink.buf[0..sink.len]);
}

test "zix tcp: frame, writeAllFD with a failed sink is BrokenPipe" {
    if (comptime !posix_only) return error.SkipZigTest;

    var buf: [2]u8 = undefined;
    var sink: RespSink = .{
        .fd = -1,
        .buf = &buf,
    };

    tl_resp_sink = &sink;
    defer tl_resp_sink = null;

    try std.testing.expectError(Error.ZixTcp_Frame_BrokenPipe, writeAllFD(-1, "oversize"));
}

test "zix tcp: frame, writeAllFD without a sink writes to the fd" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer testClose(fds);

    try writeAllFD(fds[0], "raw");

    var out: [3]u8 = undefined;
    try testReadAll(fds[1], &out);

    try std.testing.expectEqualStrings("raw", &out);
}

