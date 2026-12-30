//! ZIX Tcp dispatch async model
//!
//! ### file: src/zix/tcp/dispatch/async.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Async model: one accept loop hands each connection to a concurrent io task.
//!
//! ### note:
//!
//! The only model on every platform. config.workers is ignored.
//! run() only returns on a setup failure, or when the io cancels the accept.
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
const Config = @import("../Config.zig");
const ConnArgs = @import("../ConnArgs.zig");
const HandlerFn = @import("../handler.zig").HandlerFn;
const FrameFn = @import("../frame.zig").FrameFn;
const connection = @import("../connection.zig");
const log = @import("../log.zig");

// --------------------------------------------------------- //
// Private:

/// How long the accept loop waits when descriptors or memory ran out, in
/// milliseconds. The client that waits is reported again at once.
const ACCEPT_PAUSE_MS: u32 = 10;

/// Whether an accept failed for lack of descriptors or memory, so trying again at
/// once cannot work.
fn outOfResources(err: std.Io.net.Server.AcceptError) bool {
    return switch (err) {
        error.ProcessFdQuotaExceeded,
        error.SystemFdQuotaExceeded,
        error.SystemResources,
        => true,
        else => false,
    };
}

/// Map the server Config onto the per-connection args of one accepted stream.
fn connArgs(
    config: Config,
    handler: ?HandlerFn,
    frame_fn: ?FrameFn,
    stream: std.Io.net.Stream,
) ConnArgs {
    return .{
        .io = config.io,
        .stream = stream,
        .handler = handler,
        .frame_fn = frame_fn,
        .logger = config.logger,
    };
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// config.ip is not an IP address
    ZixTcp_Async_ResolveFailed,
    /// bind or listen on config.ip:config.port failed
    ZixTcp_Async_ListenFailed,
};

/// Listen on config.ip:config.port and serve each accepted connection.
///
/// Note:
/// - Each connection runs as a concurrent task. When the io has no
///   concurrency left, the connection runs inline on the accept loop.
/// - An accept failure is logged and the loop keeps accepting, except a
///   canceled or shut down listener, which ends run(). Out of descriptors or
///   memory, the next accept waits ACCEPT_PAUSE_MS.
///
/// Param:
/// config - Config (server configuration, config.io drives every call)
/// handler - ?HandlerFn (per-connection handler, owns each stream)
/// frame_fn - ?FrameFn (per-frame callback, wins over handler when set)
///
/// Return:
/// - void when the io cancels the accept loop
/// - Error.ZixTcp_Async_ResolveFailed when config.ip is not an IP address
/// - Error.ZixTcp_Async_ListenFailed when bind or listen fails
pub fn run(config: Config, handler: ?HandlerFn, frame_fn: ?FrameFn) Error!void {
    const io = config.io;

    const address = std.Io.net.IpAddress.resolve(
        io,
        config.ip,
        config.port,
    ) catch |err| switch (err) {
        else => {
            log.logSystem(
                config,
                .ERROR,
                "the address is not usable: {s} ({s})",
                .{ config.ip, @errorName(err) },
            );

            return Error.ZixTcp_Async_ResolveFailed;
        },
    };

    var server = address.listen(io, .{
        .mode = .stream,
        .protocol = .tcp,
        .reuse_address = true,
        .kernel_backlog = config.kernel_backlog,
    }) catch |err| switch (err) {
        else => {
            log.logSystem(
                config,
                .ERROR,
                "could not listen on {s}:{d} ({s})",
                .{ config.ip, config.port, @errorName(err) },
            );

            return Error.ZixTcp_Async_ListenFailed;
        },
    };
    defer server.deinit(io);

    // A group task frees its resources when it returns. cancel() ends the
    // connections still open when run() returns.
    var connections: std.Io.Group = .init;
    defer connections.cancel(io);

    log.logSystem(config, .INFO, "listening on {s}:{d} (async)", .{ config.ip, config.port });

    while (true) {
        const stream = server.accept(io) catch |err| switch (err) {
            error.Canceled,
            error.SocketNotListening,
            => return,
            else => {
                log.logSystem(config, .WARN, "accept error: {s}", .{@errorName(err)});
                if (!outOfResources(err)) continue;

                // Only this loop pauses, every open connection has its own task.
                const pause: std.Io.Duration = .fromMilliseconds(ACCEPT_PAUSE_MS);
                io.sleep(pause, .awake) catch |sleep_err| switch (sleep_err) {
                    error.Canceled => return,
                };

                continue;
            },
        };

        connection.applyConnTimeout(
            stream.socket.handle,
            config.recv_timeout_ms,
            config.send_timeout_ms,
        );

        const args = .{connArgs(config, handler, frame_fn, stream)};

        connections.concurrent(io, connection.dispatchConn, args) catch |err| switch (err) {
            error.ConcurrencyUnavailable => @call(.auto, connection.dispatchConn, args),
        };
    }
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const builtin = @import("builtin");
const Logger = @import("../../logger/Logger.zig");
const frame = @import("../frame.zig");
const echoHandler = @import("../handler.zig").echoHandler;

const posix_only = builtin.target.os.tag != .windows;

fn testConfig(ip: []const u8, port: u16, logger: ?*Logger) Config {
    return .{
        .io = std.testing.io,
        .ip = ip,
        .port = port,
        .dispatch_model = .ASYNC,
        .logger = logger,
    };
}

/// Reply to every frame with the same payload.
fn testEchoFrame(payload: []const u8, fd: std.posix.fd_t) void {
    frame.frameRespond(fd, payload) catch |err| switch (err) {
        // The test client reads the reply, a failure shows up there.
        else => {},
    };
}

/// A loopback port that was free a moment ago.
fn testFreePort() !u16 {
    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var probe = try address.listen(std.testing.io, .{});
    defer probe.deinit(std.testing.io);

    return probe.socket.address.getPort();
}

/// Connect to 127.0.0.1:port, retrying while the server is still starting.
fn testConnect(port: u16) !std.Io.net.Stream {
    const address = try std.Io.net.IpAddress.parse("127.0.0.1", port);

    var attempt: usize = 0;
    while (attempt < 200) : (attempt += 1) {
        if (address.connect(std.testing.io, .{ .mode = .stream })) |stream| {
            return stream;
        } else |err| switch (err) {
            error.ConnectionRefused => try std.testing.io.sleep(.fromMilliseconds(5), .awake),
            else => return err,
        }
    }

    return error.TestConnectTimedOut;
}

/// Send one frame and read the reply.
fn testRoundtrip(client: std.Io.net.Stream, payload: []const u8, out: []u8) ![]u8 {
    var write_buf: [64]u8 = undefined;
    var stream_writer = client.writer(std.testing.io, &write_buf);
    try frame.writeFrame(&stream_writer.interface, payload);

    var read_buf: [64]u8 = undefined;
    var stream_reader = client.reader(std.testing.io, &read_buf);

    return frame.readFrame(&stream_reader.interface, out);
}

test "zix tcp: async, connArgs copies the callbacks and logger" {
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    const stream: std.Io.net.Stream = .{
        .socket = .{
            .handle = -1,
            .address = .{ .ip4 = .loopback(0) },
        },
    };

    const args = connArgs(testConfig("127.0.0.1", 9300, &logger), echoHandler, null, stream);

    try std.testing.expect(args.handler.? == &echoHandler);
    try std.testing.expectEqual(@as(?FrameFn, null), args.frame_fn);
    try std.testing.expect(args.logger.? == &logger);
}

test "zix tcp: async, run with a non-IP address is ResolveFailed" {
    // Console off: the expected error line must not reach std.log.err.
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    try std.testing.expectError(
        Error.ZixTcp_Async_ResolveFailed,
        run(testConfig("not-an-ip", 9300, &logger), echoHandler, null),
    );
}

test "zix tcp: async, run on a non-local address is ListenFailed" {
    if (comptime !posix_only) return error.SkipZigTest;

    // Console off: the expected error line must not reach std.log.err.
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    try std.testing.expectError(
        Error.ZixTcp_Async_ListenFailed,
        run(testConfig("192.0.2.1", 9300, &logger), echoHandler, null),
    );
}

test "zix tcp: async, run echoes a frame through the handler" {
    if (comptime !posix_only) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    const port = try testFreePort();

    var future = try std.testing.io.concurrent(run, .{
        testConfig("127.0.0.1", port, &logger),
        echoHandler,
        null,
    });

    const client = try testConnect(port);

    var out: [16]u8 = undefined;
    const reply = try testRoundtrip(client, "ping", &out);

    client.close(std.testing.io);
    try future.cancel(std.testing.io);

    try std.testing.expectEqualStrings("ping", reply);
}

test "zix tcp: async, run serves frames through frame_fn" {
    if (comptime !posix_only) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    const port = try testFreePort();

    var future = try std.testing.io.concurrent(run, .{
        testConfig("127.0.0.1", port, &logger),
        null,
        testEchoFrame,
    });

    const client = try testConnect(port);

    var first_out: [16]u8 = undefined;
    var second_out: [16]u8 = undefined;
    const first = try testRoundtrip(client, "one", &first_out);
    const second = try testRoundtrip(client, "two", &second_out);

    client.close(std.testing.io);
    try future.cancel(std.testing.io);

    try std.testing.expectEqualStrings("one", first);
    try std.testing.expectEqualStrings("two", second);
}

test "zix tcp: async, outOfResources is true for descriptors and memory" {
    try std.testing.expect(outOfResources(error.ProcessFdQuotaExceeded));
    try std.testing.expect(outOfResources(error.SystemFdQuotaExceeded));
    try std.testing.expect(outOfResources(error.SystemResources));
}

test "zix tcp: async, outOfResources is false for a lost client" {
    try std.testing.expect(!outOfResources(error.ConnectionAborted));
}

