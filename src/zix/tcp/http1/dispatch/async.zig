//! ZIX Http1 dispatch async model
//!
//! ### file: src/zix/tcp/http1/dispatch/async.zig
//! 
//! ### author: Prana Ron
//! 
//! ---------------------------------------------------------
//! 
//! ### brief:
//! 
//! Async model: a fixed group of workers serves readable connections, idle ones
//! wait in a ConnPark without a thread.
//!
//! ### note:
//!
//! One request at a time holds a worker. An SSE or WebSocket connection holds
//! its worker until it ends, so config.workers bounds how many of those run at
//! once. The listener sits in the park too, whichever worker sees it accepts.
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
const HandlerFn = @import("../handler.zig").HandlerFn;
const async_cache = @import("../../../utils/cache/async.zig");
const conn = @import("../connection.zig");
const ConnArgs = @import("../ConnArgs.zig");
const ConnEntry = @import("../ConnEntry.zig");
const ConnPark = @import("../../../multiplexers/ConnPark.zig");
const ConnRegistry = @import("../ConnRegistry.zig");
const log = @import("../log.zig");
const Served = @import("../served.zig").Served;
const socket_poll = @import("../../../utils/socket/poll.zig");

// --------------------------------------------------------- //
// Private:

/// How often an idle worker wakes to check for a stop, in milliseconds.
const WAKE_INTERVAL_MS: u31 = 250;

/// Pause before the next accept when descriptors or memory ran out.
const ACCEPT_PAUSE_MS: u32 = 10;

/// How long a worker waits for the next request before it parks a connection,
/// in milliseconds. Only while there are fewer connections than workers.
const LINGER_MS: u32 = 1;

/// Park token of the listener. A connection uses the address of its entry.
const LISTENER_TOKEN: usize = 0;

/// What the accept path does after a failed accept.
const AcceptAction = enum {
    /// The server is stopping
    STOP,
    /// Out of descriptors or memory, wait before the next accept
    PAUSE,
    /// This connection is gone, the next one may work
    RETRY,
};

/// What every worker of one run() shares.
const Shared = struct {
    config: Config,
    args: ConnArgs,
    listener: *std.Io.net.Server,
    park: ConnPark,
    registry: ConnRegistry = .{},
    stopping: std.atomic.Value(bool) = .init(false),
    failed: std.atomic.Value(bool) = .init(false),
    /// Workers running now. The io may allow fewer than config.workers.
    workers: std.atomic.Value(usize) = .init(0),
    /// Set when a worker ends the server on its own.
    ended: std.Io.Event = .unset,
};

/// Map the server Config onto the args every connection is served with.
///
/// Param:
/// config - Config (server configuration)
/// handler - HandlerFn (top-level handler)
///
/// Return:
/// - ConnArgs
fn connArgs(config: Config, handler: HandlerFn) ConnArgs {
    return .{
        .io = config.io,
        .handler = handler,
        .logger = config.logger,
        .handler_timeout_ms = config.handler_timeout_ms,
        .send_date_header = config.send_date_header,
        .large_body_recv_buf = config.large_body_recv_buf,
        .max_recv_buf = config.recvBufSize(),
        .max_request_body = config.max_request_body,
        .ws_recv_buf = config.wsRecvBufSize(),
        .max_response_headers = config.max_response_headers.value(),
        .public_dir = config.public_dir,
        .compress = config.compress,
        .compression_min_size = config.compression_min_size,
        .compression_max_out = config.compression_max_out,
        .cache_response = config.response_cache,
        .cache_ttl_ms = config.cache_ttl_ms,
        .cache_max_entries = config.cache_max_entries,
        .cache_max_value_bytes = config.cache_max_value_bytes,
    };
}

/// Worker count: config.workers, or one per CPU when 0.
fn workerCount(workers: usize) usize {
    if (workers != 0) return workers;

    const cpu = std.Thread.getCpuCount() catch |err| switch (err) {
        else => 1,
    };

    return @max(1, cpu);
}

fn acceptAction(err: std.Io.net.Server.AcceptError) AcceptAction {
    return switch (err) {
        error.Canceled,
        error.SocketNotListening,
        => .STOP,
        error.ProcessFdQuotaExceeded,
        error.SystemFdQuotaExceeded,
        error.SystemResources,
        => .PAUSE,
        else => .RETRY,
    };
}

/// End the server from inside a worker.
fn endServer(shared: *Shared) void {
    shared.stopping.store(true, .release);
    shared.ended.set(shared.config.io);
}

fn failServer(shared: *Shared, comptime what: []const u8, err: ConnPark.Error) void {
    log.logSystem(shared.config, .ERROR, what ++ " ({s})", .{@errorName(err)});

    shared.failed.store(true, .release);
    endServer(shared);
}

/// Close a connection this worker holds and free its entry.
fn closeEntry(shared: *Shared, entry: *ConnEntry) void {
    shared.registry.deregister(entry, shared.config.io);
    _ = std.posix.system.close(entry.fd);
    std.heap.smp_allocator.destroy(entry);
}

/// Register an accepted connection and park it until its first byte.
fn admit(shared: *Shared, stream: std.Io.net.Stream) void {
    const entry = std.heap.smp_allocator.create(ConnEntry) catch |err| switch (err) {
        error.OutOfMemory => {
            stream.close(shared.config.io);

            return;
        },
    };
    entry.* = .{
        .fd = stream.socket.handle,
    };

    shared.registry.register(entry, shared.config.io) catch |err| switch (err) {
        error.ZixHttp1_ConnRegistry_Closed,
        error.ZixHttp1_ConnRegistry_ShutdownFailed,
        => return closeEntry(shared, entry),
    };

    // Past a successful watch another worker may already own the entry.
    shared.park.watch(entry.fd, @intFromPtr(entry)) catch |err| {
        log.logSystem(shared.config, .WARN, "connection dropped: {s}", .{@errorName(err)});
        closeEntry(shared, entry);
    };
}

/// Accept one connection, then hand the listener back to the park.
fn acceptOne(shared: *Shared) void {
    const io = shared.config.io;

    if (shared.listener.accept(io)) |stream| {
        admit(shared, stream);
    } else |err| {
        const action = acceptAction(err);
        if (action == .STOP) return endServer(shared);

        log.logSystem(shared.config, .WARN, "accept error: {s}", .{@errorName(err)});

        // The other workers keep serving during the pause.
        if (action == .PAUSE) {
            const pause: std.Io.Duration = .fromMilliseconds(ACCEPT_PAUSE_MS);
            io.sleep(pause, .awake) catch |sleep_err| switch (sleep_err) {
                error.Canceled => return endServer(shared),
            };
        }
    }

    shared.park.rearm(shared.listener.socket.handle, LISTENER_TOKEN) catch |err| {
        failServer(shared, "the listener could not be watched", err);
    };
}

/// Whether the next request of a served connection arrived in time to skip the
/// park. A client that asks again right away then costs no park round trip.
fn lingers(shared: *const Shared, entry: *const ConnEntry) bool {
    if (shared.stopping.load(.acquire)) return false;

    // One worker stays free for the listener and the parked connections.
    if (shared.registry.count.load(.monotonic) >= shared.workers.load(.monotonic)) {
        return false;
    }

    return socket_poll.readableWithin(entry.fd, LINGER_MS);
}

/// Serve one readable connection, then park or close it.
fn serveOne(shared: *Shared, entry: *ConnEntry) void {
    var served: Served = conn.serveEntry(shared.args, entry);
    while (served == .PARK and lingers(shared, entry)) {
        served = conn.serveEntry(shared.args, entry);
    }

    switch (served) {
        .CLOSE => closeEntry(shared, entry),
        .PARK => shared.park.rearm(entry.fd, @intFromPtr(entry)) catch |err| {
            log.logSystem(shared.config, .WARN, "connection dropped: {s}", .{@errorName(err)});
            closeEntry(shared, entry);
        },
    }
}

fn workerMain(shared: *Shared) void {
    _ = shared.workers.fetchAdd(1, .monotonic);

    const cache_held = conn.beginWorker(shared.args);
    defer conn.endWorker(cache_held);

    while (!shared.stopping.load(.acquire)) {
        const token = shared.park.wait(WAKE_INTERVAL_MS) catch |err| {
            return failServer(shared, "waiting for connections failed", err);
        } orelse {
            shared.config.io.checkCancel() catch |err| switch (err) {
                error.Canceled => return endServer(shared),
            };

            continue;
        };

        if (token == LISTENER_TOKEN) {
            acceptOne(shared);
        } else {
            serveOne(shared, @ptrFromInt(token));
        }
    }
}

/// Start the workers and wait until the server ends.
fn runWorkers(shared: *Shared) void {
    const io = shared.config.io;

    var group: std.Io.Group = .init;
    const wanted = workerCount(shared.config.workers);
    var spawned: usize = 0;
    while (spawned < wanted) : (spawned += 1) {
        group.concurrent(io, workerMain, .{shared}) catch |err| switch (err) {
            error.ConcurrencyUnavailable => break,
        };
    }

    if (spawned == 0) {
        // An io without concurrency: this thread is the only worker.
        workerMain(shared);
    } else {
        shared.ended.wait(io) catch |err| switch (err) {
            // The caller cancels run(): the normal way to stop the server.
            error.Canceled => {},
        };
    }

    // A worker blocked on a client wakes with EOF, one blocked in accept is
    // canceled, an idle one sees the flag at its next wake.
    shared.stopping.store(true, .release);
    shared.registry.shutdownAll(io);
    group.cancel(io);

    while (shared.registry.pop(io)) |entry| {
        _ = std.posix.system.close(entry.fd);
        std.heap.smp_allocator.destroy(entry);
    }
}

// --------------------------------------------------------- //
// Public:

/// ZIX Http1 async dispatch error
pub const Error = error {
    ZixHttp1_Async_ResolveFailed,
    ZixHttp1_Async_ListenFailed,
    /// The park could not be created or failed, or the target has none
    ZixHttp1_Async_SetupFailed,
};

/// Listen on config.ip:config.port and serve until the io cancels run().
///
/// Note:
/// - Every open connection is shut down before run() returns, also one in the
///   middle of a request.
/// - A failed accept is logged and never ends the server.
///
/// Param:
/// config - Config (server configuration)
/// handler - HandlerFn (top-level handler)
///
/// Return:
/// - void when the io cancels run() or the listener is shut down
/// - Error.ZixHttp1_Async_ResolveFailed when config.ip is not usable
/// - Error.ZixHttp1_Async_ListenFailed when bind or listen fails
/// - Error.ZixHttp1_Async_SetupFailed when connections cannot be watched
pub fn run(config: Config, handler: HandlerFn) Error!void {
    const io = config.io;
    const address = std.Io.net.IpAddress.resolve(
        io, config.ip, config.port,
    ) catch |err| switch (err) {
        else => return Error.ZixHttp1_Async_ResolveFailed,
    };
    var server = address.listen(io, .{
        .mode = .stream,
        .reuse_address = true,
        .kernel_backlog = config.kernel_backlog,
    }) catch |err| switch (err) {
        else => return Error.ZixHttp1_Async_ListenFailed,
    };
    defer server.deinit(io);

    // Frees the per-thread response caches, now or when the last open
    // connection ends.
    defer _ = async_cache.reclaim();

    std.log.info("TODO: connection timeout sweep, timer, & detach", .{});

    const park = ConnPark.init() catch |err| {
        log.logSystem(config, .ERROR, "connections cannot be watched ({s})", .{@errorName(err)});

        return Error.ZixHttp1_Async_SetupFailed;
    };

    var shared: Shared = .{
        .config = config,
        .args = connArgs(config, handler),
        .listener = &server,
        .park = park,
    };
    defer shared.park.deinit();

    shared.park.watch(server.socket.handle, LISTENER_TOKEN) catch |err| {
        log.logSystem(
            config,
            .ERROR,
            "the listener cannot be watched ({s})",
            .{@errorName(err)},
        );

        return Error.ZixHttp1_Async_SetupFailed;
    };

    log.logSystem(
        config,
        .INFO,
        "listening on {s}:{d} (async)",
        .{ config.ip, config.port },
    );

    runWorkers(&shared);

    if (shared.failed.load(.acquire)) return Error.ZixHttp1_Async_SetupFailed;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const Request = @import("../Request.zig");
const Response = @import("../Response.zig");
const Context = @import("../Context.zig");

fn mockHandler(_: *Request, _: *Response, _: *Context) anyerror!void {}

fn testConfig() Config {
    return .{
        .io = std.testing.io,
        .ip = "127.0.0.1",
        .port = 0,
        .dispatch_model = .ASYNC,
    };
}

const builtin = @import("builtin");
const Logger = @import("../../../logger/Logger.zig");
const pair = @import("../../../utils/socket/pair.zig");

const posix_only = builtin.target.os.tag != .windows;

const REQUEST = "GET / HTTP/1.1\r\nHost: zix\r\n\r\n";

fn okHandler(_: *Request, res: *Response, _: *Context) anyerror!void {
    try res.send("ok");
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

/// Send bytes and expect one 200 answer inside three seconds.
fn testExchange(client: std.Io.net.Stream, bytes: []const u8) !void {
    const fd = client.socket.handle;
    const rc = std.posix.system.write(fd, bytes.ptr, bytes.len);
    if (std.posix.errno(rc) != .SUCCESS) return error.TestWriteFailed;

    if (!try socket_poll.waitReady(fd, socket_poll.READABLE, 3000)) return error.TestNoAnswer;

    var buf: [1024]u8 = undefined;
    const count = try std.posix.read(fd, &buf);

    try std.testing.expect(std.mem.startsWith(u8, buf[0..count], "HTTP/1.1 200"));
}

/// One server on its own io, so a limit or a leak stays inside the test.
const TestServer = struct {
    threaded: std.Io.Threaded,
    logger: Logger,
    port: u16,
    future: std.Io.Future(Error!void),

    fn start(self: *TestServer, workers: usize) !void {
        return self.startLimited(workers, .unlimited);
    }

    fn startLimited(self: *TestServer, workers: usize, limit: std.Io.Limit) !void {
        self.threaded = .init(std.testing.allocator, .{
            .async_limit = .limited(2),
            .concurrent_limit = limit,
        });
        self.logger = try Logger.init(std.testing.allocator, .{});
        self.port = try testFreePort();

        var config = testConfig();
        config.io = self.threaded.io();
        config.port = self.port;
        config.workers = workers;
        config.logger = &self.logger;

        self.future = try self.threaded.io().concurrent(run, .{ config, okHandler });
    }

    fn stop(self: *TestServer) Error!void {
        defer {
            self.threaded.deinit();
            self.logger.deinit();
        }

        return self.future.cancel(self.threaded.io());
    }
};

/// Whether a readable connection lingers with live connections on workers.
fn testLingers(live: usize, workers: usize, stopping: bool) !bool {
    var fds: [2]std.posix.fd_t = undefined;
    try pair.open(std.testing.io, &fds);
    defer for (fds) |fd| {
        _ = std.posix.system.close(fd);
    };
    _ = std.posix.system.write(fds[1], "x", 1);

    const shared: Shared = .{
        .config = testConfig(),
        .args = connArgs(testConfig(), mockHandler),
        .listener = undefined,
        .park = undefined,
        .workers = .init(workers),
        .registry = .{ .count = .init(live) },
        .stopping = .init(stopping),
    };
    const entry: ConnEntry = .{
        .fd = fds[0],
    };

    return lingers(&shared, &entry);
}

test "zix http1: async, connArgs carries the request knobs" {
    var config = testConfig();
    config.handler_timeout_ms = 250;
    config.send_date_header = false;
    config.large_body_recv_buf = 1 << 20;
    config.max_recv_buf = 2 * 1024 * 1024;
    config.max_request_body = 3 * 1024 * 1024;
    config.max_response_headers = .LARGE;
    config.ws_recv_buf = 32 * 1024;

    const args = connArgs(config, mockHandler);

    try std.testing.expectEqual(@as(u32, 250), args.handler_timeout_ms);
    try std.testing.expect(!args.send_date_header);
    try std.testing.expectEqual(@as(usize, 1 << 20), args.large_body_recv_buf);
    try std.testing.expectEqual(@as(usize, 2 * 1024 * 1024), args.max_recv_buf);
    try std.testing.expectEqual(@as(usize, 3 * 1024 * 1024), args.max_request_body);
    try std.testing.expectEqual(@as(usize, 64), args.max_response_headers);
    try std.testing.expectEqual(@as(usize, 32 * 1024), args.ws_recv_buf);
}

test "zix http1: async, connArgs carries the compression knobs" {
    var config = testConfig();
    config.compress = true;
    config.compression_min_size = 512;
    config.compression_max_out = 1024;

    const args = connArgs(config, mockHandler);

    try std.testing.expect(args.compress);
    try std.testing.expectEqual(@as(usize, 512), args.compression_min_size);
    try std.testing.expectEqual(@as(usize, 1024), args.compression_max_out);
}

test "zix http1: async, connArgs carries the cache knobs" {
    var config = testConfig();
    config.response_cache = true;
    config.cache_ttl_ms = 5000;
    config.cache_max_entries = 64;
    config.cache_max_value_bytes = 4096;

    const args = connArgs(config, mockHandler);

    try std.testing.expect(args.cache_response);
    try std.testing.expectEqual(@as(u32, 5000), args.cache_ttl_ms);
    try std.testing.expectEqual(@as(u32, 64), args.cache_max_entries);
    try std.testing.expectEqual(@as(u32, 4096), args.cache_max_value_bytes);
}

test "zix http1: async, connArgs carries the public dir" {
    var config = testConfig();
    config.public_dir = "public";

    const args = connArgs(config, mockHandler);

    try std.testing.expectEqualStrings("public", args.public_dir);
}

test "zix http1: async, connArgs falls back on a zero recv buffer" {
    var config = testConfig();
    config.max_recv_buf = 0;

    const args = connArgs(config, mockHandler);

    try std.testing.expectEqual(config.recvBufSize(), args.max_recv_buf);
}

test "zix http1: async, connArgs keeps the default body limit" {
    const args = connArgs(testConfig(), mockHandler);

    try std.testing.expectEqual(@as(usize, 2 * 1024 * 1024), args.max_request_body);
}

test "zix http1: async, run has the dispatch signature" {
    const info = @typeInfo(@TypeOf(run)).@"fn";

    try std.testing.expectEqual(@as(usize, 2), info.param_types.len);
    try std.testing.expect(info.param_types[0].? == Config);
    try std.testing.expect(info.param_types[1].? == HandlerFn);

    const ret = @typeInfo(info.return_type.?);
    try std.testing.expect(std.meta.activeTag(ret) == .error_union);
    try std.testing.expect(std.meta.activeTag(@typeInfo(ret.error_union.payload)) == .void);
}

test "zix http1: async, handler type is the shared contract" {
    const Expected = *const fn (*Request, *Response, *Context) anyerror!void;

    try std.testing.expect(HandlerFn == Expected);
}

test "zix http1: async, run returns cleanly on cancel" {
    if (comptime !posix_only) return error.SkipZigTest;

    var server: TestServer = undefined;
    try server.start(1);

    const client = try testConnect(server.port);
    defer client.close(std.testing.io);
    const answer = testExchange(client, REQUEST);

    try server.stop();
    try answer;
}

test "zix http1: async, idle connections do not hold a new one" {
    if (comptime !posix_only) return error.SkipZigTest;

    var server: TestServer = undefined;
    try server.start(1);

    var idle: [8]std.Io.net.Stream = undefined;
    for (&idle) |*stream| stream.* = try testConnect(server.port);
    const client = try testConnect(server.port);
    const answer = testExchange(client, REQUEST);

    // The clients leave first, so a server that waits on them can stop too.
    for (&idle) |stream| stream.close(std.testing.io);
    client.close(std.testing.io);
    const stopped = server.stop();

    try answer;
    try stopped;
}

test "zix http1: async, an idle connection is served again after it was parked" {
    if (comptime !posix_only) return error.SkipZigTest;

    var server: TestServer = undefined;
    try server.start(1);

    const client = try testConnect(server.port);
    const first = testExchange(client, REQUEST);
    try std.testing.io.sleep(.fromMilliseconds(20), .awake);
    const second = testExchange(client, REQUEST);

    client.close(std.testing.io);
    const stopped = server.stop();

    try first;
    try second;
    try stopped;
}

test "zix http1: async, many connections on a few workers all get answers" {
    if (comptime !posix_only) return error.SkipZigTest;

    var server: TestServer = undefined;
    try server.start(3);

    var clients: [40]std.Io.net.Stream = undefined;
    for (&clients) |*client| client.* = try testConnect(server.port);

    var failures: usize = 0;
    for (0..3) |_| {
        for (&clients) |client| testExchange(client, REQUEST) catch {
            failures += 1;
        };
    }

    for (&clients) |client| client.close(std.testing.io);
    try server.stop();

    try std.testing.expectEqual(@as(usize, 0), failures);
}

test "zix http1: async, stopping ends the idle connections" {
    if (comptime !posix_only) return error.SkipZigTest;

    var server: TestServer = undefined;
    try server.start(2);

    const client = try testConnect(server.port);
    defer client.close(std.testing.io);
    const answer = testExchange(client, REQUEST);

    try server.stop();
    try answer;

    var buf: [16]u8 = undefined;
    try std.testing.expectEqual(0, try std.posix.read(client.socket.handle, &buf));
}

test "zix http1: async, stopping ends a request that never finished" {
    if (comptime !posix_only) return error.SkipZigTest;

    var server: TestServer = undefined;
    try server.start(1);

    const client = try testConnect(server.port);
    defer client.close(std.testing.io);
    const partial = "GET / HTTP/1.1\r\nHost:";
    _ = std.posix.system.write(client.socket.handle, partial, partial.len);
    try std.testing.io.sleep(.fromMilliseconds(20), .awake);

    try server.stop();
}

test "zix http1: async, serves on fewer workers than asked for" {
    if (comptime !posix_only) return error.SkipZigTest;

    var server: TestServer = undefined;
    // One slot runs the server itself, two are left for eight workers.
    try server.startLimited(8, .limited(3));

    const client = try testConnect(server.port);
    const answer = testExchange(client, REQUEST);

    client.close(std.testing.io);
    const stopped = server.stop();

    try answer;
    try stopped;
}

test "zix http1: async, serves without any concurrency for its workers" {
    if (comptime !posix_only) return error.SkipZigTest;

    var server: TestServer = undefined;
    // The one slot runs the server, so run() is its own only worker.
    try server.startLimited(8, .limited(1));

    const client = try testConnect(server.port);
    const answer = testExchange(client, REQUEST);

    client.close(std.testing.io);
    const stopped = server.stop();

    try answer;
    try stopped;
}

test "zix http1: async, lingers with a worker to spare" {
    if (comptime !posix_only) return error.SkipZigTest;

    try std.testing.expect(try testLingers(1, 2, false));
}

test "zix http1: async, lingers not once every worker has a connection" {
    if (comptime !posix_only) return error.SkipZigTest;

    try std.testing.expect(!try testLingers(2, 2, false));
}

test "zix http1: async, lingers not while the server stops" {
    if (comptime !posix_only) return error.SkipZigTest;

    try std.testing.expect(!try testLingers(1, 2, true));
}

test "zix http1: async, acceptAction stops on cancel and a closed listener" {
    try std.testing.expectEqual(AcceptAction.STOP, acceptAction(error.Canceled));
    try std.testing.expectEqual(AcceptAction.STOP, acceptAction(error.SocketNotListening));
}

test "zix http1: async, acceptAction pauses when descriptors or memory run out" {
    try std.testing.expectEqual(AcceptAction.PAUSE, acceptAction(error.ProcessFdQuotaExceeded));
    try std.testing.expectEqual(AcceptAction.PAUSE, acceptAction(error.SystemFdQuotaExceeded));
    try std.testing.expectEqual(AcceptAction.PAUSE, acceptAction(error.SystemResources));
}

test "zix http1: async, acceptAction retries after an aborted connection" {
    try std.testing.expectEqual(AcceptAction.RETRY, acceptAction(error.ConnectionAborted));
}

test "zix http1: async, workerCount keeps an explicit count" {
    try std.testing.expectEqual(@as(usize, 3), workerCount(3));
}

test "zix http1: async, workerCount of 0 is at least one" {
    try std.testing.expect(workerCount(0) >= 1);
}

