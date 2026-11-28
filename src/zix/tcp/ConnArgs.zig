//! ZIX Tcp ConnArgs
//!
//! ### file: src/zix/tcp/ConnArgs.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Everything one accepted connection needs to be served, passed by value to
//! the task that serves it.
//!
//! ### note:
//!
//! Exactly one of handler or frame_fn is set. When both are set, frame_fn wins.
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
const HandlerFn = @import("handler.zig").HandlerFn;
const FrameFn = @import("frame.zig").FrameFn;
const Logger = @import("../logger/Logger.zig");

// --------------------------------------------------------- //
// Fields:

/// Io backend of the server.
io: std.Io,
/// The accepted connection.
stream: std.Io.net.Stream,
/// Per-connection handler. It owns and closes the stream.
handler: ?HandlerFn = null,
/// Per-frame callback. The frame loop owns and closes the stream.
frame_fn: ?FrameFn = null,
/// Per-connection logger. Caller owns.
logger: ?*Logger = null,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn mockHandler(stream: std.Io.net.Stream, io: std.Io) void {
    stream.close(io);
}

fn mockFrame(_: []const u8, _: std.posix.fd_t) void {}

fn testStream() std.Io.net.Stream {
    return .{
        .socket = .{
            .handle = -1,
            .address = .{ .ip4 = .loopback(0) },
        },
    };
}

test "zix tcp: ConnArgs, callbacks and logger default to null" {
    const args: Self = .{
        .io = std.testing.io,
        .stream = testStream(),
    };

    try std.testing.expectEqual(@as(?HandlerFn, null), args.handler);
    try std.testing.expectEqual(@as(?FrameFn, null), args.frame_fn);
    try std.testing.expectEqual(@as(?*Logger, null), args.logger);
}

test "zix tcp: ConnArgs, keeps the handler" {
    const args: Self = .{
        .io = std.testing.io,
        .stream = testStream(),
        .handler = mockHandler,
    };

    try std.testing.expect(args.handler.? == &mockHandler);
    try std.testing.expectEqual(@as(?FrameFn, null), args.frame_fn);
}

test "zix tcp: ConnArgs, keeps the frame callback" {
    const args: Self = .{
        .io = std.testing.io,
        .stream = testStream(),
        .frame_fn = mockFrame,
    };

    try std.testing.expect(args.frame_fn.? == &mockFrame);
    try std.testing.expectEqual(@as(?HandlerFn, null), args.handler);
}

test "zix tcp: ConnArgs, keeps the stream handle" {
    const args: Self = .{
        .io = std.testing.io,
        .stream = testStream(),
    };

    try std.testing.expectEqual(@as(std.posix.fd_t, -1), args.stream.socket.handle);
}

