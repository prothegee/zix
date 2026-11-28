//! ZIX Tcp
//!
//! ### file: src/zix/tcp/Tcp.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Zix Tcp namespace: the raw TCP stream server surface.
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
// Public:

/// TCP stream server, with a per-connection handler or a per-frame callback.
///
/// Usage:
/// ```zig
/// var server = try zix.Tcp.Server.init(zix.Tcp.echoHandler, .{
///     .io = io,
///     .ip = "127.0.0.1",
///     .port = 9043,
///     .dispatch_model = .ASYNC,
/// });
/// defer server.deinit();
///
/// try server.run();
/// ```
pub const Server = @import("Server.zig");

/// Server config: address, dispatch model, workers, buffers, timeouts, logger.
pub const ServerConfig = @import("Config.zig");

/// Connection dispatch model.
pub const DispatchModel = @import("../shared/dispatch.zig").Model;

/// Per-connection handler type: fn (stream, io) void.
pub const HandlerFn = @import("handler.zig").HandlerFn;

/// Per-frame callback type: fn (payload, fd) void.
pub const FrameFn = @import("frame.zig").FrameFn;

/// Send one length-prefixed reply from a FrameFn.
pub const frameRespond = @import("frame.zig").frameRespond;

/// Built-in handler: reads length-prefixed frames and echoes each back.
pub const echoHandler = @import("handler.zig").echoHandler;

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn probeHandler(_: std.Io.net.Stream, _: std.Io) void {}

fn probeFrame(_: []const u8, _: std.posix.fd_t) void {}

test "zix tcp: Tcp, exposes the server" {
    try std.testing.expect(@hasDecl(@This().Server, "init"));
    try std.testing.expect(@hasDecl(@This().Server, "initArgs"));
    try std.testing.expect(@hasDecl(@This().Server, "initFramed"));
    try std.testing.expect(@hasDecl(@This().Server, "initFramedArgs"));
    try std.testing.expect(@hasDecl(@This().Server, "run"));
    try std.testing.expect(@hasDecl(@This().Server, "deinit"));
}

test "zix tcp: Tcp, ServerConfig is the Config record" {
    try std.testing.expect(@This().ServerConfig == @import("Config.zig"));
}

test "zix tcp: Tcp, DispatchModel is the shared model" {
    try std.testing.expect(@This().DispatchModel == @import("../shared/dispatch.zig").Model);
}

test "zix tcp: Tcp, HandlerFn takes a stream and io" {
    const handler: @This().HandlerFn = probeHandler;

    try std.testing.expect(handler == &probeHandler);
}

test "zix tcp: Tcp, FrameFn takes a payload and fd" {
    const frame_fn: @This().FrameFn = probeFrame;

    try std.testing.expect(frame_fn == &probeFrame);
}

test "zix tcp: Tcp, echoHandler matches HandlerFn" {
    const handler: @This().HandlerFn = @This().echoHandler;

    try std.testing.expect(handler == &@import("handler.zig").echoHandler);
}

test "zix tcp: Tcp, frameRespond is the frame reply helper" {
    try std.testing.expect(@This().frameRespond == @import("frame.zig").frameRespond);
}

test "zix tcp: Tcp, has no Http re-export" {
    try std.testing.expect(!@hasDecl(@This(), "Http"));
}

test "zix tcp: Tcp, Server init rejects a zero port" {
    const result = @This().Server.init(@This().echoHandler, .{
        .io = std.testing.io,
        .ip = "127.0.0.1",
        .port = 0,
        .dispatch_model = .ASYNC,
    });

    try std.testing.expectError(@This().Server.Error.ZixTcp_Server_PortNotConfigured, result);
}

