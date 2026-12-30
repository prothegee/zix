//! ZIX fix dispatch async
//!
//! ### file: src/zix/tcp/fix/dispatch/async.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The .ASYNC dispatch model of the FIX server: one accept loop, one
//! concurrent task per session.
//!
//! ### note:
//!
//! Portable, the only FIX model off Linux.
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
const ServeOpts = @import("../ServeOpts.zig");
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

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// config.ip is not an IP address
    ZixFix_Async_ResolveFailed,
    /// bind or listen on config.ip:config.port failed
    ZixFix_Async_ListenFailed,
};

/// Listen on config.ip:config.port and serve each session.
///
/// Note:
/// - Each session runs as a concurrent task. When the io has no concurrency
///   left, the session runs inline on the accept loop.
/// - An accept failure is logged and the loop keeps accepting, except a
///   canceled or shut down listener, which ends run(). Out of descriptors or
///   memory, the next accept waits ACCEPT_PAUSE_MS.
///
/// Param:
/// config - Config (server configuration, config.io drives every call)
/// opts - ServeOpts (serving knobs of every session)
///
/// Return:
/// - void when the io cancels the accept loop
/// - Error.ZixFix_Async_ResolveFailed when config.ip is not an IP address
/// - Error.ZixFix_Async_ListenFailed when bind or listen fails
pub fn run(config: Config, opts: ServeOpts) Error!void {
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

            return Error.ZixFix_Async_ResolveFailed;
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

            return Error.ZixFix_Async_ListenFailed;
        },
    };
    defer server.deinit(io);

    // A group task frees its resources when it returns. cancel() ends the
    // sessions still open when run() returns.
    var sessions: std.Io.Group = .init;
    defer sessions.cancel(io);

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

        const args = .{ConnArgs{
            .io = io,
            .stream = stream,
            .comp_id = config.comp_id,
            .opts = opts,
        }};

        sessions.concurrent(io, connection.dispatchConn, args) catch |err| switch (err) {
            error.ConcurrencyUnavailable => @call(.auto, connection.dispatchConn, args),
        };
    }
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const builtin = @import("builtin");
const Logger = @import("../../../logger/Logger.zig");
const wire = @import("../wire.zig");
const builder = @import("../builder.zig");
const parser = @import("../parser.zig");
const msg_type = @import("../msg_type.zig");
const Field = @import("../Field.zig");

const linux_only = builtin.target.os.tag == .linux;

fn testConfig(ip: []const u8, port: u16, logger: ?*Logger) Config {
    return .{
        .io = std.testing.io,
        .ip = ip,
        .port = port,
        .comp_id = "ZIX",
        .dispatch_model = .ASYNC,
        .logger = logger,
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

/// Send Logon and Logout over a new connection, return every reply byte.
fn testSession(port: u16, out: []u8) ![]const u8 {
    const client = try testConnect(port);
    defer client.close(std.testing.io);

    var msg: [wire.MAX_MSG_SIZE]u8 = undefined;
    var len = try builder.buildMessage(&msg, "CLIENT", "ZIX", 1, msg_type.Logon, &.{});
    len += try builder.buildMessage(msg[len..], "CLIENT", "ZIX", 2, msg_type.Logout, &.{});

    var write_buf: [64]u8 = undefined;
    var stream_writer = client.writer(std.testing.io, &write_buf);
    try stream_writer.interface.writeAll(msg[0..len]);
    try stream_writer.interface.flush();

    var stream_reader = client.reader(std.testing.io, out);
    const reader = &stream_reader.interface;
    while (true) {
        reader.fillMore() catch |err| switch (err) {
            error.EndOfStream => break,
            else => return err,
        };
    }

    return reader.buffered();
}

test "zix fix: async, serves one session" {
    if (comptime !linux_only) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    const port = try testFreePort();
    var future = try std.testing.io.concurrent(run, .{
        testConfig("127.0.0.1", port, &logger),
        ServeOpts{},
    });

    var buf: [wire.MAX_MSG_SIZE]u8 = undefined;
    const got = testSession(port, &buf);

    try future.cancel(std.testing.io);

    var types: [64]u8 = undefined;
    try std.testing.expectEqualStrings("A,5", try testTypes(try got, &types));
}

test "zix fix: async, a non-IP address is ResolveFailed" {
    if (comptime !linux_only) return error.SkipZigTest;

    // Console off: the expected error line must not reach std.log.err.
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    try std.testing.expectError(
        Error.ZixFix_Async_ResolveFailed,
        run(testConfig("not-an-ip", 9048, &logger), .{}),
    );
}

test "zix fix: async, a non-local address is ListenFailed" {
    if (comptime !linux_only) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    try std.testing.expectError(
        Error.ZixFix_Async_ListenFailed,
        run(testConfig("192.0.2.1", 9048, &logger), .{}),
    );
}

test "zix fix: async, outOfResources is true for descriptors and memory" {
    try std.testing.expect(outOfResources(error.ProcessFdQuotaExceeded));
    try std.testing.expect(outOfResources(error.SystemFdQuotaExceeded));
    try std.testing.expect(outOfResources(error.SystemResources));
}

test "zix fix: async, outOfResources is false for a lost client" {
    try std.testing.expect(!outOfResources(error.ConnectionAborted));
}

