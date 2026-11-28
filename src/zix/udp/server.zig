//! ZIX Udp server
//!
//! ### file: src/zix/udp/server.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Typed UDP server: Server(Packet) receives fixed-size datagrams of a
//! caller extern struct and acks, echoes, or relays them.
//!
//! ### note:
//!
//! A generic factory: the record is shaped by Packet, so it is the returned
//! type, not a file-scope struct. The server relays raw bytes and never
//! decodes the packet. It runs one receive loop on config.io whatever the
//! dispatch model, the dispatch models apply to Raw only.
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
const ClientRecord = @import("ClientRecord.zig");
const Config = @import("Config.zig");
const Logger = @import("../logger/Logger.zig");
const args_mod = @import("args.zig");
const feedback = @import("feedback.zig");
const log = @import("log.zig");
const socket_poll = @import("../utils/socket/poll.zig");

// --------------------------------------------------------- //
// Private:

/// Largest UDP payload over IPv4 (RFC 768): 65,535 - 8 (UDP header) - 20
/// (IPv4 header).
const MAX_PAYLOAD: usize = 65_507;

/// Text buffer for one formatted peer address.
const ADDR_BUF_SIZE: usize = 64;

const ClientList = std.array_list.Managed(ClientRecord);

/// Poll interval in milliseconds. A value at or below 0 is a plain
/// non-blocking check.
fn pollInterval(poll_timeout_ms: i64) u32 {
    if (poll_timeout_ms <= 0) return 0;

    return @intCast(@min(poll_timeout_ms, std.math.maxInt(u32)));
}

/// Format an IPv4 peer as a.b.c.d:port into buf.
fn fmtAddr(from: std.Io.net.IpAddress, buf: []u8) []const u8 {
    return switch (from) {
        .ip4 => |addr| std.fmt.bufPrint(buf, "{d}.{d}.{d}.{d}:{d}", .{
            addr.bytes[0],
            addr.bytes[1],
            addr.bytes[2],
            addr.bytes[3],
            addr.port,
        }) catch |err| switch (err) {
            error.NoSpaceLeft => "?",
        },
        .ip6 => "ipv6",
    };
}

/// Drop every client silent for timeout_ms or longer.
fn checkDisconnections(
    clients: *ClientList,
    now: std.Io.Clock.Timestamp,
    timeout_ms: i64,
    logger: ?*Logger,
) void {
    var index: usize = 0;
    while (index < clients.items.len) {
        const record = clients.items[index];
        const silent = std.Io.Clock.Timestamp.durationTo(record.last_seen, now);
        if (silent.raw.toMilliseconds() < timeout_ms) {
            index += 1;

            continue;
        }

        _ = clients.swapRemove(index);

        if (logger) |active| {
            var addr_buf: [ADDR_BUF_SIZE]u8 = undefined;
            active.system(.INFO, "udp", "client disconnected: {s} index={d} total={d}", .{
                fmtAddr(record.from, &addr_buf),
                record.index,
                clients.items.len,
            });
        }
    }
}

/// Parse config.ip and bind the server socket.
fn bindSocket(config: Config) Error!std.Io.net.Socket {
    const address = std.Io.net.IpAddress.parse(config.ip, config.port) catch |err| switch (err) {
        else => {
            log.logSystem(
                config,
                .ERROR,
                "the address is not usable: {s} ({s})",
                .{ config.ip, @errorName(err) },
            );

            return Error.ZixUdp_Server_ResolveFailed;
        },
    };

    return address.bind(config.io, .{
        .mode = .dgram,
        .protocol = .udp,
    }) catch |err| switch (err) {
        else => {
            log.logSystem(
                config,
                .ERROR,
                "could not bind {s}:{d} ({s})",
                .{ config.ip, config.port, @errorName(err) },
            );

            return Error.ZixUdp_Server_BindFailed;
        },
    };
}

/// Send bytes to dest, log a failed send on the logger.
fn sendTo(
    socket: std.Io.net.Socket,
    config: Config,
    dest: *const std.Io.net.IpAddress,
    bytes: []const u8,
    comptime what: []const u8,
) void {
    socket.send(config.io, dest, bytes) catch |err| switch (err) {
        else => log.warnPacket(config, what ++ " error: {s}", .{@errorName(err)}),
    };
}

/// Record a packet from the peer at from, return its index.
fn trackClient(
    clients: *ClientList,
    from: std.Io.net.IpAddress,
    now: std.Io.Clock.Timestamp,
    next_index: *usize,
    logger: ?*Logger,
) usize {
    for (clients.items) |*record| {
        if (!record.from.eql(&from)) continue;

        record.last_seen = now;

        return record.index;
    }

    const index = next_index.*;
    next_index.* += 1;

    clients.append(.{
        .from = from,
        .last_seen = now,
        .index = index,
    }) catch |err| switch (err) {
        // The packet is still served, only the tracking is skipped.
        error.OutOfMemory => return index,
    };

    if (logger) |active| {
        var addr_buf: [ADDR_BUF_SIZE]u8 = undefined;
        active.system(.INFO, "udp", "client connected: {s} index={d} total={d}", .{
            fmtAddr(from, &addr_buf),
            index,
            clients.items.len,
        });
    }

    return index;
}

/// Copy every client address for one broadcast. Empty when broadcast is off
/// or the copy cannot be allocated.
fn snapshotPeers(config: Config, clients: *const ClientList) []std.Io.net.IpAddress {
    if (!config.broadcast or clients.items.len == 0) return &.{};

    const peers = config.allocator.alloc(
        std.Io.net.IpAddress,
        clients.items.len,
    ) catch |err| switch (err) {
        // The packet is still acked and echoed, only the relay is skipped.
        error.OutOfMemory => return &.{},
    };
    for (clients.items, peers) |record, *peer| peer.* = record.from;

    return peers;
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// config.port is 0
    ZixUdp_Server_PortNotConfigured,
    /// config.ip is not an IP address
    ZixUdp_Server_ResolveFailed,
    /// bind on config.ip:config.port failed
    ZixUdp_Server_BindFailed,
};

/// UDP server typed to a caller extern struct packet.
///
/// Note:
/// - A datagram that is not exactly @sizeOf(Packet) bytes is dropped, and
///   answered with a NACK when config.error_report is set.
///
/// Usage:
/// ```zig
/// const MyServer = zix.Udp.Server(MyPacket);
///
/// var server = try MyServer.init(config, .{});
/// defer server.deinit();
///
/// try server.run();
/// ```
///
/// Param:
/// Packet - comptime type (an extern struct of at most 65,507 bytes)
///
/// Return:
/// - type (the server record with init, deinit, and run)
pub fn Server(comptime Packet: type) type {
    if (@sizeOf(Packet) > MAX_PAYLOAD) {
        @compileError("Packet size exceeds the max UDP payload of 65,507 bytes (RFC 768)");
    }

    return struct {
        config: Config,

        const Self = @This();

        /// One accepted packet, served by processPacket.
        const Task = struct {
            buf: [@sizeOf(Packet)]u8,
            from: std.Io.net.IpAddress,
            /// Shared by every task, a UDP send is atomic per datagram.
            socket: std.Io.net.Socket,
            config: Config,
            /// Broadcast snapshot, freed by processPacket.
            peers: []std.Io.net.IpAddress,
        };

        /// Ack, echo, and relay one accepted packet.
        fn processPacket(task: Task) void {
            defer if (task.peers.len > 0) task.config.allocator.free(task.peers);

            if (task.config.logger) |active| {
                var addr_buf: [ADDR_BUF_SIZE]u8 = undefined;
                active.packet(.RECV, fmtAddr(task.from, &addr_buf), @sizeOf(Packet), null);
            }

            if (task.config.auto_ack) {
                sendTo(task.socket, task.config, &task.from, &.{feedback.ACK_BYTE}, "ack");
            }

            if (task.config.auto_echo) {
                sendTo(task.socket, task.config, &task.from, &task.buf, "echo");
            }

            // No sender validation: a spoofed source still triggers a relay.
            for (task.peers) |*peer| {
                sendTo(task.socket, task.config, peer, &task.buf, "broadcast");
            }
        }

        /// Create a server.
        ///
        /// Note:
        /// - args is std.process.Args or .{}. With config.allow_args set, its
        ///   --ip and --port override the config, otherwise it is ignored.
        ///
        /// Param:
        /// config - Config (server configuration)
        /// args - anytype (std.process.Args, or .{} for none)
        ///
        /// Return:
        /// - Self
        /// - Error.ZixUdp_Server_PortNotConfigured when the final port is 0
        pub fn init(config: Config, args: anytype) Error!Self {
            var resolved = config;
            if (comptime @TypeOf(args) == std.process.Args) {
                if (resolved.allow_args) resolved = args_mod.applyServerArgs(resolved, args);
            }

            if (resolved.port == 0) return Error.ZixUdp_Server_PortNotConfigured;

            return .{
                .config = resolved,
            };
        }

        /// No-op: run() releases its socket and tasks itself.
        pub fn deinit(self: *Self) void {
            _ = self;
        }

        /// Bind and serve until config.io cancels the loop.
        ///
        /// Note:
        /// - A cancel is seen within one poll interval.
        ///
        /// Return:
        /// - void when config.io cancels the loop
        /// - Error.ZixUdp_Server_ResolveFailed when config.ip is not an IP address
        /// - Error.ZixUdp_Server_BindFailed when the bind fails
        pub fn run(self: *Self) Error!void {
            const config = self.config;
            const io = config.io;

            const socket = try bindSocket(config);
            defer socket.close(io);

            log.logSystem(config, .INFO, "listening on {s}:{d}", .{ config.ip, config.port });
            if (config.dispatch_model != .ASYNC) {
                log.logSystem(
                    config,
                    .WARN,
                    "typed UDP uses the ASYNC receive loop, {s} applies only to zix.Udp.Raw",
                    .{@tagName(config.dispatch_model)},
                );
            }

            var clients = ClientList.init(config.allocator);
            defer clients.deinit();

            // A group task frees its resources when it returns. cancel() ends
            // the tasks still running when run() returns.
            var tasks: std.Io.Group = .init;
            defer tasks.cancel(io);

            const poll_ms = pollInterval(config.poll_timeout_ms);
            var last_check = std.Io.Clock.Timestamp.now(io, .awake);
            var next_index: usize = 1;

            while (true) {
                io.checkCancel() catch |err| switch (err) {
                    error.Canceled => return,
                };

                // Readiness first, then a plain receive: a timed std.Io
                // receive needs Io concurrency, Windows has none for a socket.
                const ready = socket_poll.waitReady(
                    socket.handle,
                    socket_poll.READABLE,
                    poll_ms,
                ) catch |err| switch (err) {
                    // No readiness backend: the receive blocks instead, and
                    // the disconnect check waits for the next packet.
                    error.ZixUtils_SocketPoll_Unsupported => true,
                    error.ZixUtils_SocketPoll_Failed => {
                        log.warnPacket(config, "poll error: {s}", .{@errorName(err)});

                        continue;
                    },
                };
                if (!ready) {
                    const now = std.Io.Clock.Timestamp.now(io, .awake);
                    checkDisconnections(&clients, now, config.conn_timeout_ms, config.logger);
                    last_check = now;

                    continue;
                }

                var buf: [@sizeOf(Packet)]u8 = undefined;
                const message = socket.receive(io, &buf) catch |err| switch (err) {
                    error.Canceled => return,
                    else => {
                        log.warnPacket(config, "receive error: {s}", .{@errorName(err)});

                        continue;
                    },
                };

                if (message.flags.trunc or message.data.len != @sizeOf(Packet)) {
                    if (config.error_report) {
                        sendTo(socket, config, &message.from, &.{feedback.NACK_BYTE}, "nack");
                    }
                    log.warnPacket(config, "drop: expected {d} bytes, got {d} trunc={}", .{
                        @sizeOf(Packet),
                        message.data.len,
                        message.flags.trunc,
                    });

                    continue;
                }

                const now = std.Io.Clock.Timestamp.now(io, .awake);
                _ = trackClient(&clients, message.from, now, &next_index, config.logger);

                // Check even when packets arrive back to back.
                const since = std.Io.Clock.Timestamp.durationTo(last_check, now);
                if (since.raw.toMilliseconds() >= config.poll_timeout_ms) {
                    checkDisconnections(&clients, now, config.conn_timeout_ms, config.logger);
                    last_check = now;
                }

                const task: Task = .{
                    .buf = buf,
                    .from = message.from,
                    .socket = socket,
                    .config = config,
                    .peers = snapshotPeers(config, &clients),
                };

                tasks.concurrent(io, processPacket, .{task}) catch |err| switch (err) {
                    error.ConcurrencyUnavailable => processPacket(task),
                };
            }
        }
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const TestPacket = extern struct {
    id: [4]u8,
    value: u32,
};

const TestServer = Server(TestPacket);

const posix_only = builtin.target.os.tag != .windows;

fn testConfig(port: u16, logger: ?*Logger) Config {
    return .{
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        .ip = "127.0.0.1",
        .port = port,
        .dispatch_model = .ASYNC,
        .poll_timeout_ms = 20,
        .logger = logger,
    };
}

fn testArgs(comptime vector: []const [*:0]const u8) std.process.Args {
    return .{
        .vector = vector,
    };
}

/// Bind a loopback UDP socket on a free port.
fn testBind() !std.Io.net.Socket {
    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);

    return address.bind(std.testing.io, .{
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

fn testPacket(value: u32) TestPacket {
    return .{
        .id = "test".*,
        .value = value,
    };
}

/// Track the peer 127.0.0.1:port as seen now.
fn testTrack(clients: *ClientList, port: u16, next_index: *usize) !usize {
    const peer = try std.Io.net.IpAddress.parse("127.0.0.1", port);
    const now = std.Io.Clock.Timestamp.now(std.testing.io, .awake);

    return trackClient(clients, peer, now, next_index, null);
}

/// Wait up to 50 ms for one datagram on client.
fn testReceive(client: std.Io.net.Socket, out: []u8) !?[]u8 {
    if (!try socket_poll.waitReady(client.handle, socket_poll.READABLE, 50)) return null;

    const message = try client.receive(std.testing.io, out);

    return message.data;
}

/// Send bytes to the server until a datagram comes back, retrying while the
/// server is still binding.
fn testExchange(client: std.Io.net.Socket, port: u16, bytes: []const u8, out: []u8) ![]u8 {
    const dest = try std.Io.net.IpAddress.parse("127.0.0.1", port);

    var attempt: usize = 0;
    while (attempt < 100) : (attempt += 1) {
        try client.send(std.testing.io, &dest, bytes);

        if (try testReceive(client, out)) |reply| return reply;
    }

    return error.TestNoReply;
}

test "zix udp: Server, init with port zero is PortNotConfigured" {
    try std.testing.expectError(
        Error.ZixUdp_Server_PortNotConfigured,
        TestServer.init(testConfig(0, null), .{}),
    );
}

test "zix udp: Server, init with a nonzero port succeeds" {
    var server = try TestServer.init(testConfig(9100, null), .{});
    defer server.deinit();

    try std.testing.expectEqual(@as(u16, 9100), server.config.port);
}

test "zix udp: Server, init keeps the config fields" {
    var config = testConfig(9200, null);
    config.broadcast = true;
    config.auto_ack = true;

    const server = try TestServer.init(config, .{});

    try std.testing.expectEqual(std.testing.allocator.ptr, server.config.allocator.ptr);
    try std.testing.expect(server.config.broadcast);
    try std.testing.expect(server.config.auto_ack);
}

test "zix udp: Server, init applies the port override with allow_args" {
    if (comptime !posix_only or builtin.target.os.tag == .wasi) return error.SkipZigTest;

    var config = testConfig(9100, null);
    config.allow_args = true;

    const server = try TestServer.init(config, testArgs(&.{ "prog", "--port", "9054" }));

    try std.testing.expectEqual(@as(u16, 9054), server.config.port);
}

test "zix udp: Server, init ignores args without allow_args" {
    if (comptime !posix_only or builtin.target.os.tag == .wasi) return error.SkipZigTest;

    const server = try TestServer.init(
        testConfig(9100, null),
        testArgs(&.{ "prog", "--port", "9054" }),
    );

    try std.testing.expectEqual(@as(u16, 9100), server.config.port);
}

test "zix udp: Server, init with a port override of 0 is PortNotConfigured" {
    if (comptime !posix_only or builtin.target.os.tag == .wasi) return error.SkipZigTest;

    var config = testConfig(9100, null);
    config.allow_args = true;

    try std.testing.expectError(
        Error.ZixUdp_Server_PortNotConfigured,
        TestServer.init(config, testArgs(&.{ "prog", "--port", "0" })),
    );
}

test "zix udp: Server, pollInterval of a negative value is 0" {
    try std.testing.expectEqual(@as(u32, 0), pollInterval(-5));
}

test "zix udp: Server, pollInterval of 0 is 0" {
    try std.testing.expectEqual(@as(u32, 0), pollInterval(0));
}

test "zix udp: Server, pollInterval keeps a normal value" {
    try std.testing.expectEqual(@as(u32, 2000), pollInterval(2000));
}

test "zix udp: Server, pollInterval past the u32 max is clamped" {
    try std.testing.expectEqual(
        @as(u32, std.math.maxInt(u32)),
        pollInterval(std.math.maxInt(i64)),
    );
}

test "zix udp: Server, fmtAddr formats an IPv4 peer" {
    var buf: [ADDR_BUF_SIZE]u8 = undefined;
    const from = try std.Io.net.IpAddress.parse("127.0.0.1", 9101);

    try std.testing.expectEqualStrings("127.0.0.1:9101", fmtAddr(from, &buf));
}

test "zix udp: Server, fmtAddr names an IPv6 peer" {
    var buf: [ADDR_BUF_SIZE]u8 = undefined;
    const from = try std.Io.net.IpAddress.parse("::1", 9101);

    try std.testing.expectEqualStrings("ipv6", fmtAddr(from, &buf));
}

test "zix udp: Server, fmtAddr in a too small buffer falls back" {
    var buf: [4]u8 = undefined;
    const from = try std.Io.net.IpAddress.parse("127.0.0.1", 9101);

    try std.testing.expectEqualStrings("?", fmtAddr(from, &buf));
}

test "zix udp: Server, trackClient gives a new peer the next index" {
    var clients = ClientList.init(std.testing.allocator);
    defer clients.deinit();

    var next_index: usize = 1;

    try std.testing.expectEqual(@as(usize, 1), try testTrack(&clients, 9101, &next_index));
    try std.testing.expectEqual(@as(usize, 2), try testTrack(&clients, 9102, &next_index));
    try std.testing.expectEqual(@as(usize, 2), clients.items.len);
}

test "zix udp: Server, trackClient keeps the index of a known peer" {
    var clients = ClientList.init(std.testing.allocator);
    defer clients.deinit();

    var next_index: usize = 1;
    _ = try testTrack(&clients, 9101, &next_index);

    try std.testing.expectEqual(@as(usize, 1), try testTrack(&clients, 9101, &next_index));
    try std.testing.expectEqual(@as(usize, 1), clients.items.len);
}

test "zix udp: Server, checkDisconnections drops a silent client" {
    var clients = ClientList.init(std.testing.allocator);
    defer clients.deinit();

    var next_index: usize = 1;
    _ = try testTrack(&clients, 9101, &next_index);

    checkDisconnections(&clients, std.Io.Clock.Timestamp.now(std.testing.io, .awake), 0, null);

    try std.testing.expectEqual(@as(usize, 0), clients.items.len);
}

test "zix udp: Server, checkDisconnections keeps a client inside the timeout" {
    var clients = ClientList.init(std.testing.allocator);
    defer clients.deinit();

    var next_index: usize = 1;
    _ = try testTrack(&clients, 9101, &next_index);

    checkDisconnections(&clients, clients.items[0].last_seen, 60_000, null);

    try std.testing.expectEqual(@as(usize, 1), clients.items.len);
}

test "zix udp: Server, snapshotPeers is empty without broadcast" {
    var clients = ClientList.init(std.testing.allocator);
    defer clients.deinit();

    var next_index: usize = 1;
    _ = try testTrack(&clients, 9101, &next_index);

    const peers = snapshotPeers(testConfig(9100, null), &clients);

    try std.testing.expectEqual(@as(usize, 0), peers.len);
}

test "zix udp: Server, snapshotPeers copies every client with broadcast" {
    var clients = ClientList.init(std.testing.allocator);
    defer clients.deinit();

    var next_index: usize = 1;
    _ = try testTrack(&clients, 9101, &next_index);
    _ = try testTrack(&clients, 9102, &next_index);

    var config = testConfig(9100, null);
    config.broadcast = true;

    const peers = snapshotPeers(config, &clients);
    defer std.testing.allocator.free(peers);

    try std.testing.expectEqual(@as(usize, 2), peers.len);
    try std.testing.expect(peers[1].eql(&clients.items[1].from));
}

test "zix udp: Server, run with a non-IP address is ResolveFailed" {
    // Console off: the expected error line must not reach std.log.err.
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(9100, &logger);
    config.ip = "not-an-ip";

    var server = try TestServer.init(config, .{});

    try std.testing.expectError(Error.ZixUdp_Server_ResolveFailed, server.run());
}

test "zix udp: Server, run on a non-local address is BindFailed" {
    if (comptime !posix_only) return error.SkipZigTest;

    // Console off: the expected error line must not reach std.log.err.
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(9100, &logger);
    config.ip = "192.0.2.1";

    var server = try TestServer.init(config, .{});

    try std.testing.expectError(Error.ZixUdp_Server_BindFailed, server.run());
}

test "zix udp: Server, run with auto_echo echoes the packet" {
    if (comptime !posix_only) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(try testFreePort(), &logger);
    config.auto_echo = true;

    var server = try TestServer.init(config, .{});
    var future = try std.testing.io.concurrent(TestServer.run, .{&server});

    const client = try testBind();
    defer client.close(std.testing.io);

    const sent = testPacket(42);
    var out: [64]u8 = undefined;
    const reply = testExchange(client, config.port, std.mem.asBytes(&sent), &out);

    try future.cancel(std.testing.io);

    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&sent), try reply);
}

test "zix udp: Server, run with auto_ack answers an ACK byte" {
    if (comptime !posix_only) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(try testFreePort(), &logger);
    config.auto_ack = true;

    var server = try TestServer.init(config, .{});
    var future = try std.testing.io.concurrent(TestServer.run, .{&server});

    const client = try testBind();
    defer client.close(std.testing.io);

    const sent = testPacket(1);
    var out: [64]u8 = undefined;
    const reply = testExchange(client, config.port, std.mem.asBytes(&sent), &out);

    try future.cancel(std.testing.io);

    try std.testing.expectEqualSlices(u8, &.{feedback.ACK_BYTE}, try reply);
}

test "zix udp: Server, run with error_report answers a short datagram with NACK" {
    if (comptime !posix_only) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(try testFreePort(), &logger);
    config.error_report = true;
    config.auto_echo = true;

    var server = try TestServer.init(config, .{});
    var future = try std.testing.io.concurrent(TestServer.run, .{&server});

    const client = try testBind();
    defer client.close(std.testing.io);

    var out: [64]u8 = undefined;
    const reply = testExchange(client, config.port, "bad", &out);

    try future.cancel(std.testing.io);

    try std.testing.expectEqualSlices(u8, &.{feedback.NACK_BYTE}, try reply);
}

test "zix udp: Server, run without error_report drops a short datagram silently" {
    if (comptime !posix_only) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(try testFreePort(), &logger);
    config.auto_echo = true;

    var server = try TestServer.init(config, .{});
    var future = try std.testing.io.concurrent(TestServer.run, .{&server});

    const client = try testBind();
    defer client.close(std.testing.io);

    // A full packet first proves the server is up before the short one.
    const sent = testPacket(5);
    var out: [64]u8 = undefined;
    const echo = testExchange(client, config.port, std.mem.asBytes(&sent), &out);

    const dest = try std.Io.net.IpAddress.parse("127.0.0.1", config.port);
    try client.send(std.testing.io, &dest, "bad");

    // Late echoes of the retried full packet may still arrive, a NACK never.
    var no_nack = true;
    var late_out: [64]u8 = undefined;
    while (try testReceive(client, &late_out)) |late| {
        if (late.len != @sizeOf(TestPacket)) no_nack = false;
    }

    try future.cancel(std.testing.io);

    _ = try echo;
    try std.testing.expect(no_nack);
}

test "zix udp: Server, run with broadcast relays a packet to every client" {
    if (comptime !posix_only) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig(try testFreePort(), &logger);
    config.broadcast = true;

    var server = try TestServer.init(config, .{});
    var future = try std.testing.io.concurrent(TestServer.run, .{&server});

    const first = try testBind();
    defer first.close(std.testing.io);

    const second = try testBind();
    defer second.close(std.testing.io);

    // Each client hears its own packet once it is registered.
    const from_first = testPacket(1);
    const from_second = testPacket(2);
    var out: [64]u8 = undefined;
    _ = try testExchange(first, config.port, std.mem.asBytes(&from_first), &out);
    _ = try testExchange(second, config.port, std.mem.asBytes(&from_second), &out);

    var relayed = false;
    var attempt: usize = 0;
    while (!relayed and attempt < 20) : (attempt += 1) {
        const data = try testReceive(first, &out) orelse continue;
        if (data.len != @sizeOf(TestPacket)) continue;

        const got = std.mem.bytesToValue(TestPacket, data[0..@sizeOf(TestPacket)]);
        relayed = got.value == 2;
    }

    try future.cancel(std.testing.io);

    try std.testing.expect(relayed);
}

