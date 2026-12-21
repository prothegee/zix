//! ZIX Udp dispatch async model
//!
//! ### file: src/zix/udp/dispatch/async.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Raw .ASYNC model: one worker on the calling thread. Linux batches with
//! recvmmsg and sendmmsg, other targets take one datagram per std.Io receive.
//!
//! ### note:
//!
//! The Linux loop wakes every WAKE_INTERVAL_MS (SO_RCVTIMEO), so a cancel of
//! config.io is seen even when no datagram arrives.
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
const linux = std.os.linux;
const Config = @import("../Config.zig");
const HandlerFn = @import("../handler.zig").HandlerFn;
const RecvBatch = @import("../datagram/RecvBatch.zig");
const SendBatch = @import("../datagram/SendBatch.zig");
const address = @import("../datagram/address.zig");
const cpu_affinity = @import("../../multiplexers/cpu_affinity.zig");
const gso = @import("../datagram/gso.zig");
const log = @import("../log.zig");
const serve = @import("../serve.zig");
const socket = @import("../datagram/socket.zig");

// --------------------------------------------------------- //
// Private:

const IS_LINUX = builtin.target.os.tag == .linux;

/// How often the Linux loop wakes to check for a cancel, in milliseconds.
const WAKE_INTERVAL_MS: u32 = 250;

/// SO_BUSY_POLL, not named by std.os.linux.
const SO_BUSY_POLL: u32 = 46;

/// The descriptor the portable loop hands the sink. Never opened and never
/// sent on: the batch carries a PortableSink.
const NO_SOCKET: std.posix.socket_t = if (builtin.target.os.tag == .windows)
    std.os.windows.INVALID_HANDLE_VALUE
else
    -1;

/// Spin up to us microseconds before the socket sleeps. 0 leaves it unset.
fn setBusyPoll(fd: std.posix.socket_t, us: u32) void {
    if (comptime !IS_LINUX) return;
    if (us == 0) return;

    const value: c_int = @intCast(@min(us, std.math.maxInt(c_int)));
    std.posix.setsockopt(
        fd,
        linux.SOL.SOCKET,
        SO_BUSY_POLL,
        std.mem.asBytes(&value),
    ) catch |err| switch (err) {
        // Best effort: a kernel without SO_BUSY_POLL keeps sleeping normally.
        else => {},
    };
}

/// Bound a blocking receive on fd to ms milliseconds.
fn setRecvTimeout(fd: std.posix.socket_t, ms: u32) void {
    if (comptime !IS_LINUX) return;

    const timeout: std.posix.timeval = .{
        .sec = @intCast(ms / 1000),
        .usec = @intCast((ms % 1000) * 1000),
    };
    std.posix.setsockopt(
        fd,
        linux.SOL.SOCKET,
        linux.SO.RCVTIMEO,
        std.mem.asBytes(&timeout),
    ) catch |err| switch (err) {
        // Best effort: without it the loop sees a cancel at the next datagram.
        else => {},
    };
}

/// Map a socket error onto the same condition of this module.
fn socketError(err: socket.Error) Error {
    return switch (err) {
        error.ZixUdp_Socket_ParseFailed => Error.ZixUdp_Async_ParseFailed,
        error.ZixUdp_Socket_SocketFailed => Error.ZixUdp_Async_SocketFailed,
        error.ZixUdp_Socket_ReusePortFailed => Error.ZixUdp_Async_ReusePortFailed,
        error.ZixUdp_Socket_BindFailed => Error.ZixUdp_Async_BindFailed,
    };
}

/// Map a send batch error onto the same condition of this module.
fn sendBatchError(err: SendBatch.Error) Error {
    return switch (err) {
        error.ZixUdp_SendBatch_OutOfMemory => Error.ZixUdp_Async_OutOfMemory,
        error.ZixUdp_SendBatch_SendFailed => Error.ZixUdp_Async_SendFailed,
    };
}

/// Map a receive batch error onto the same condition of this module.
fn recvBatchError(err: RecvBatch.Error) Error {
    return switch (err) {
        error.ZixUdp_RecvBatch_OutOfMemory => Error.ZixUdp_Async_OutOfMemory,
        error.ZixUdp_RecvBatch_RecvFailed => Error.ZixUdp_Async_RecvFailed,
    };
}

/// Open the raw socket of the Linux loop.
fn openSocket(config: Config) Error!std.posix.socket_t {
    return socket.open(config.ip, config.port, config.reuse_address) catch |err| switch (err) {
        error.ZixUdp_Socket_ParseFailed => {
            log.logSystem(config, .ERROR, "the address is not usable: {s}", .{config.ip});

            return socketError(err);
        },
        error.ZixUdp_Socket_SocketFailed,
        error.ZixUdp_Socket_ReusePortFailed,
        error.ZixUdp_Socket_BindFailed,
        => {
            log.logSystem(
                config,
                .ERROR,
                "raw bind failed on {s}:{d} ({s})",
                .{ config.ip, config.port, @errorName(err) },
            );

            return socketError(err);
        },
    };
}

/// Allocate the send batch of a loop.
fn initSendBatch(config: Config) Error!SendBatch {
    const buf_bytes = config.send_batch * config.max_recv_buf;

    return SendBatch.init(
        config.allocator,
        config.send_batch,
        buf_bytes,
    ) catch |err| sendBatchError(err);
}

/// Linux loop: a recvmmsg batch in, the handler per datagram, sendmmsg out.
fn runBatched(comptime handler: HandlerFn, config: Config) Error!void {
    // With reuse_address the worker may share a port, so it is pinned like a
    // per-core worker. A lone worker stays unpinned.
    if (config.reuse_address) cpu_affinity.pinToCpu(0);

    const fd = try openSocket(config);
    defer socket.close(fd);

    log.logSystem(
        config,
        .INFO,
        "raw listening on {s}:{d} (single worker)",
        .{ config.ip, config.port },
    );

    setBusyPoll(fd, config.busy_poll_us);
    setRecvTimeout(fd, WAKE_INTERVAL_MS);

    var rx = RecvBatch.init(
        config.allocator,
        config.recv_batch,
        config.max_recv_buf,
    ) catch |err| return recvBatchError(err);
    defer rx.deinit();

    var tx = try initSendBatch(config);
    defer tx.deinit();

    tx.gso = config.gso_enabled and gso.probe(fd);

    while (true) {
        config.io.checkCancel() catch |err| switch (err) {
            error.Canceled => return,
        };

        const count = rx.recv(fd) catch |err| switch (err) {
            error.ZixUdp_RecvBatch_RecvFailed,
            error.ZixUdp_RecvBatch_OutOfMemory,
            => {
                log.warnPacket(config, "raw recv error: {s}", .{@errorName(err)});

                continue;
            },
        };

        for (0..count) |index| serve.serveDatagram(handler, rx.get(index), &tx, fd);

        tx.flush(fd) catch |err| switch (err) {
            error.ZixUdp_SendBatch_SendFailed,
            error.ZixUdp_SendBatch_OutOfMemory,
            => {
                log.warnPacket(config, "raw send error: {s}", .{@errorName(err)});
                tx.reset();
            },
        };
    }
}

/// Portable loop: one datagram per std.Io receive, replies sent one by one.
fn runPortable(comptime handler: HandlerFn, config: Config) Error!void {
    const io = config.io;

    const bind_addr = std.Io.net.IpAddress.parse(
        config.ip,
        config.port,
    ) catch |err| switch (err) {
        else => {
            log.logSystem(config, .ERROR, "the address is not usable: {s}", .{config.ip});

            return Error.ZixUdp_Async_ParseFailed;
        },
    };

    const bound = bind_addr.bind(io, .{
        .mode = .dgram,
        .protocol = .udp,
    }) catch |err| switch (err) {
        else => {
            log.logSystem(
                config,
                .ERROR,
                "raw bind failed on {s}:{d} ({s})",
                .{ config.ip, config.port, @errorName(err) },
            );

            return Error.ZixUdp_Async_BindFailed;
        },
    };
    defer bound.close(io);

    log.logSystem(
        config,
        .INFO,
        "raw listening on {s}:{d} (fallback)",
        .{ config.ip, config.port },
    );

    const buf = config.allocator.alloc(u8, config.max_recv_buf) catch |err| switch (err) {
        error.OutOfMemory => return Error.ZixUdp_Async_OutOfMemory,
    };
    defer config.allocator.free(buf);

    var tx = try initSendBatch(config);
    defer tx.deinit();

    // A handler that fills the batch flushes it mid-handler with NO_SOCKET,
    // the portable sink makes that flush reach the wire.
    tx.portable = .{
        .socket = bound,
        .io = io,
    };

    while (true) {
        const message = bound.receive(io, buf) catch |err| switch (err) {
            error.Canceled => return,
            else => {
                log.warnPacket(config, "raw receive error: {s}", .{@errorName(err)});

                continue;
            },
        };

        serve.serveDatagram(handler, .{
            .data = message.data,
            .from = address.ipToSockaddr6(message.from),
        }, &tx, NO_SOCKET);

        tx.flushPortable(bound, io);
    }
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// config.ip is not an IP address
    /// E.Q.: error.ZixUdp_Socket_ParseFailed
    ZixUdp_Async_ParseFailed,
    /// E.Q.: error.ZixUdp_Socket_SocketFailed
    ZixUdp_Async_SocketFailed,
    /// E.Q.: error.ZixUdp_Socket_ReusePortFailed
    ZixUdp_Async_ReusePortFailed,
    /// bind on config.ip:config.port failed
    /// E.Q.: error.ZixUdp_Socket_BindFailed
    ZixUdp_Async_BindFailed,
    /// The receive or send batch could not be allocated
    /// E.Q.: error.ZixUdp_RecvBatch_OutOfMemory, error.ZixUdp_SendBatch_OutOfMemory
    ZixUdp_Async_OutOfMemory,
    /// E.Q.: error.ZixUdp_RecvBatch_RecvFailed
    ZixUdp_Async_RecvFailed,
    /// E.Q.: error.ZixUdp_SendBatch_SendFailed
    ZixUdp_Async_SendFailed,
};

/// Serve raw datagrams on one worker until config.io cancels the loop.
///
/// Param:
/// handler - comptime HandlerFn (the raw handler)
/// config - Config (server configuration)
///
/// Return:
/// - void when config.io cancels the loop
/// - Error.ZixUdp_Async_ParseFailed when config.ip is not an IP address
/// - Error.ZixUdp_Async_SocketFailed when the socket cannot be created
/// - Error.ZixUdp_Async_ReusePortFailed when SO_REUSEPORT is refused
/// - Error.ZixUdp_Async_BindFailed when the bind fails
/// - Error.ZixUdp_Async_OutOfMemory when a batch cannot be allocated
pub fn run(comptime handler: HandlerFn, config: Config) Error!void {
    if (comptime IS_LINUX) return runBatched(handler, config);

    return runPortable(handler, config);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const Logger = @import("../../logger/Logger.zig");
const Sink = @import("../Sink.zig");
const socket_poll = @import("../../utils/socket/poll.zig");

fn testEcho(datagram: []const u8, _: *const std.Io.net.IpAddress, sink: *Sink) void {
    sink.reply(datagram);
}

/// Reply three times, more than a one-reply batch holds.
fn testTriple(datagram: []const u8, _: *const std.Io.net.IpAddress, sink: *Sink) void {
    sink.reply(datagram);
    sink.reply(datagram);
    sink.reply(datagram);
}

/// run bound to testEcho, a concurrent task takes no comptime parameter.
fn testRunEcho(config: Config) Error!void {
    return run(testEcho, config);
}

/// runPortable bound to testEcho.
fn testPortableEcho(config: Config) Error!void {
    return runPortable(testEcho, config);
}

/// runPortable bound to testTriple.
fn testPortableTriple(config: Config) Error!void {
    return runPortable(testTriple, config);
}

fn testConfig(port: u16, logger: ?*Logger) Config {
    return .{
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        .ip = "127.0.0.1",
        .port = port,
        .dispatch_model = .ASYNC,
        .logger = logger,
    };
}

/// Bind a loopback std.Io UDP socket on a free port.
fn testBind() !std.Io.net.Socket {
    const local = try std.Io.net.IpAddress.parse("127.0.0.1", 0);

    return local.bind(std.testing.io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
}

/// A loopback UDP port that was free a moment ago.
fn testFreePort() !u16 {
    const probe = try testBind();
    defer probe.close(std.testing.io);

    return probe.address.getPort();
}

/// Send bytes to the server until a datagram comes back, retrying while the
/// server is still binding.
fn testExchange(client: std.Io.net.Socket, port: u16, bytes: []const u8, out: []u8) ![]u8 {
    const dest = try std.Io.net.IpAddress.parse("127.0.0.1", port);

    var attempt: usize = 0;
    while (attempt < 100) : (attempt += 1) {
        try client.send(std.testing.io, &dest, bytes);

        if (try socket_poll.waitReady(client.handle, socket_poll.READABLE, 50)) {
            const message = try client.receive(std.testing.io, out);

            return message.data;
        }
    }

    return error.TestNoReply;
}

test "zix udp: async, socketError keeps the condition name" {
    try std.testing.expectEqual(
        Error.ZixUdp_Async_ParseFailed,
        socketError(error.ZixUdp_Socket_ParseFailed),
    );
    try std.testing.expectEqual(
        Error.ZixUdp_Async_SocketFailed,
        socketError(error.ZixUdp_Socket_SocketFailed),
    );
    try std.testing.expectEqual(
        Error.ZixUdp_Async_ReusePortFailed,
        socketError(error.ZixUdp_Socket_ReusePortFailed),
    );
    try std.testing.expectEqual(
        Error.ZixUdp_Async_BindFailed,
        socketError(error.ZixUdp_Socket_BindFailed),
    );
}

test "zix udp: async, sendBatchError keeps the condition name" {
    try std.testing.expectEqual(
        Error.ZixUdp_Async_OutOfMemory,
        sendBatchError(error.ZixUdp_SendBatch_OutOfMemory),
    );
    try std.testing.expectEqual(
        Error.ZixUdp_Async_SendFailed,
        sendBatchError(error.ZixUdp_SendBatch_SendFailed),
    );
}

test "zix udp: async, recvBatchError keeps the condition name" {
    try std.testing.expectEqual(
        Error.ZixUdp_Async_OutOfMemory,
        recvBatchError(error.ZixUdp_RecvBatch_OutOfMemory),
    );
    try std.testing.expectEqual(
        Error.ZixUdp_Async_RecvFailed,
        recvBatchError(error.ZixUdp_RecvBatch_RecvFailed),
    );
}

test "zix udp: async, setRecvTimeout splits seconds and microseconds" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    const fd = try socket.open("127.0.0.1", 0, false);
    defer socket.close(fd);

    setRecvTimeout(fd, 1500);

    var timeout: std.posix.timeval = undefined;
    var len: std.posix.socklen_t = @sizeOf(std.posix.timeval);
    const rc = linux.getsockopt(
        fd,
        linux.SOL.SOCKET,
        linux.SO.RCVTIMEO,
        @ptrCast(&timeout),
        &len,
    );
    if (linux.errno(rc) != .SUCCESS) return error.SkipZigTest;

    try std.testing.expectEqual(@as(@TypeOf(timeout.sec), 1), timeout.sec);
    try std.testing.expectEqual(@as(@TypeOf(timeout.usec), 500_000), timeout.usec);
}

test "zix udp: async, setBusyPoll with zero is a no-op" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    const fd = try socket.open("127.0.0.1", 0, false);
    defer socket.close(fd);

    setBusyPoll(fd, 0);
}

test "zix udp: async, run with a non-IP address is ParseFailed" {
    // Console off: the expected error line must not reach std.log.err.
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(9100, &logger);
    config.ip = "not-an-ip";

    try std.testing.expectError(Error.ZixUdp_Async_ParseFailed, run(testEcho, config));
}

test "zix udp: async, run on a non-local address is BindFailed" {
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(9100, &logger);
    config.ip = "192.0.2.1";

    try std.testing.expectError(Error.ZixUdp_Async_BindFailed, run(testEcho, config));
}

test "zix udp: async, run without memory for a batch is OutOfMemory" {
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(try testFreePort(), &logger);
    config.allocator = std.testing.failing_allocator;

    try std.testing.expectError(Error.ZixUdp_Async_OutOfMemory, run(testEcho, config));
}

test "zix udp: async, run echoes a datagram until canceled" {
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    const config = testConfig(try testFreePort(), &logger);
    var future = try std.testing.io.concurrent(testRunEcho, .{config});

    const client = try testBind();
    defer client.close(std.testing.io);

    var out: [64]u8 = undefined;
    const reply = testExchange(client, config.port, "ping", &out);

    try future.cancel(std.testing.io);

    try std.testing.expectEqualStrings("ping", try reply);
}

test "zix udp: async, runPortable echoes a datagram until canceled" {
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    const config = testConfig(try testFreePort(), &logger);
    var future = try std.testing.io.concurrent(testPortableEcho, .{config});

    const client = try testBind();
    defer client.close(std.testing.io);

    var out: [64]u8 = undefined;
    const reply = testExchange(client, config.port, "ping", &out);

    try future.cancel(std.testing.io);

    try std.testing.expectEqualStrings("ping", try reply);
}

test "zix udp: async, runPortable flushes a full batch mid-handler" {
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(try testFreePort(), &logger);
    config.send_batch = 1;
    var future = try std.testing.io.concurrent(testPortableTriple, .{config});

    const client = try testBind();
    defer client.close(std.testing.io);

    var out: [64]u8 = undefined;
    const first = testExchange(client, config.port, "x", &out);

    var extra: usize = 0;
    while (try socket_poll.waitReady(client.handle, socket_poll.READABLE, 100)) {
        _ = try client.receive(std.testing.io, &out);
        extra += 1;
    }

    try future.cancel(std.testing.io);

    _ = try first;
    try std.testing.expect(extra >= 2);
}

