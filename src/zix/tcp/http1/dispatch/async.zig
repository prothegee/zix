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
const tlz = @import("tlz");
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
const tls_conn = @import("../../../multiplexers/tls_conn.zig");
const tls_mux = @import("../tls_mux.zig");
const TlsConn = @import("../tls_mux/TlsConn.zig");
const TlsPeers = @import("../TlsPeers.zig");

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
    /// The identity of a TLS listener, null for cleartext
    tls: ?*const tlz.Context,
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

/// Free a connection that is in no registry, then close its socket. The TLS state
/// goes first, so a socket number in use again never looks like the old peer.
fn freeEntry(entry: *ConnEntry) void {
    if (entry.tls) |tls| tls.destroy();

    _ = std.posix.system.close(entry.fd);
    std.heap.smp_allocator.destroy(entry);
}

/// Close a connection this worker holds and free its entry.
fn closeEntry(shared: *Shared, entry: *ConnEntry) void {
    shared.registry.deregister(entry, shared.config.io);
    freeEntry(entry);
}

/// Best effort: a kernel that rejects TCP_NODELAY still serves the request.
fn setNoDelay(fd: std.posix.fd_t) void {
    // std.posix.TCP is void on the BSDs: TCP_NODELAY is 1 there.
    const nodelay: u32 = if (comptime std.posix.TCP != void) std.posix.TCP.NODELAY else 1;

    std.posix.setsockopt(
        fd,
        std.posix.IPPROTO.TCP,
        nodelay,
        std.mem.asBytes(&@as(c_int, 1)),
    ) catch |err| switch (err) {
        else => {},
    };
}

/// Make fd non-blocking, as the TLS mux reads until the socket would block.
///
/// Return:
/// - bool (false when the kernel refused)
fn setNonBlock(fd: std.posix.fd_t) bool {
    const rc = std.posix.system.fcntl(fd, std.posix.F.GETFL, @as(u32, 0));
    switch (std.posix.errno(rc)) {
        .SUCCESS => {},
        else => return false,
    }

    const nonblock: usize = 1 << @bitOffsetOf(std.posix.O, "NONBLOCK");
    const flags: usize = @as(usize, @intCast(rc)) | nonblock;

    return switch (std.posix.errno(std.posix.system.fcntl(fd, std.posix.F.SETFL, flags))) {
        .SUCCESS => true,
        else => false,
    };
}

/// The TLS state of a fresh connection, null when it cannot be served.
fn createTls(shared: *Shared, fd: std.posix.fd_t, ctx: *const tlz.Context) ?*TlsConn {
    if (!setNonBlock(fd)) return null;

    setNoDelay(fd);

    const config = &shared.config;
    const conn_tls = TlsConn.create(
        config.io,
        fd,
        shared.args.handler,
        ctx,
        config.max_request_body,
    ) orelse return null;
    conn_tls.transport.stage_max = tls_conn.PARKED_STAGE_MAX;
    conn_tls.close_after_stream = true;

    return conn_tls;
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

    if (shared.tls) |ctx| {
        entry.tls = createTls(shared, entry.fd, ctx) orelse {
            log.logSystem(shared.config, .WARN, "connection dropped: no TLS state", .{});

            return freeEntry(entry);
        };
    }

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

/// Flush what is staged, then read and serve.
///
/// Param:
/// tls_buf - []u8 (this worker's WebSocket payload and output staging)
///
/// Return:
/// - bool (false when the connection must close)
fn serveTls(shared: *const Shared, conn_tls: *TlsConn, tls_buf: []u8) bool {
    const transport = &conn_tls.transport;

    {
        // A broadcast from another thread may stage bytes on a WebSocket.
        const slot = TlsPeers.shared.acquire(transport.fd);
        defer if (slot) |held| held.release();

        if (!transport.flush()) return false;
        if (transport.want_out) return true;
        if (transport.wclose) return false;
    }

    const payload_len = shared.config.wsRecvBufSize();
    if (!tls_mux.onReadable(conn_tls, tls_buf[0..payload_len], tls_buf[payload_len..])) {
        return false;
    }

    return transport.want_out or !transport.wclose;
}

/// Park a served TLS connection: for room to write while an answer is still
/// staged, for the next request otherwise.
fn parkTls(shared: *Shared, entry: *ConnEntry, conn_tls: *TlsConn) void {
    const token = @intFromPtr(entry);
    const fd = entry.fd;

    const parked = parked: {
        const slot = TlsPeers.shared.acquire(fd);
        defer if (slot) |held| held.release();

        break :parked if (conn_tls.transport.want_out)
            shared.park.rearmWritable(fd, token)
        else
            shared.park.rearm(fd, token);
    };

    // Past a successful park another worker may already own the entry.
    parked catch |err| {
        log.logSystem(shared.config, .WARN, "connection dropped: {s}", .{@errorName(err)});
        closeEntry(shared, entry);
    };
}

/// Close a TLS connection. A handshake that never finished is logged at DEBUG,
/// not WARN, because a scanner on a public port would flood the log.
fn endTls(shared: *Shared, entry: *ConnEntry, conn_tls: *const TlsConn) void {
    if (!conn_tls.transport.tls.established) {
        log.logSystem(shared.config, .DEBUG, "tls handshake not finished", .{});
    }

    closeEntry(shared, entry);
}

/// Serve one ready connection, then park or close it.
fn serveOne(shared: *Shared, entry: *ConnEntry, tls_buf: []u8) void {
    if (entry.tls) |conn_tls| {
        if (!serveTls(shared, conn_tls, tls_buf)) return endTls(shared, entry, conn_tls);

        return parkTls(shared, entry, conn_tls);
    }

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

/// The WebSocket buffers of a TLS worker: payload staging, then output staging.
/// Empty on a cleartext listener.
///
/// Return:
/// - []u8 (free it with the smp allocator)
/// - null when out of memory, the server is ending
fn allocTlsBuf(shared: *Shared) ?[]u8 {
    if (shared.tls == null) return &.{};

    const len = shared.config.wsRecvBufSize() + tls_mux.RESPONSE_BUF_SIZE;

    return std.heap.smp_allocator.alloc(u8, len) catch |err| switch (err) {
        error.OutOfMemory => {
            log.logSystem(shared.config, .ERROR, "no memory for the TLS buffers", .{});
            shared.failed.store(true, .release);
            endServer(shared);

            return null;
        },
    };
}

fn workerMain(shared: *Shared) void {
    const tls_buf = allocTlsBuf(shared) orelse return;
    defer std.heap.smp_allocator.free(tls_buf);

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
            serveOne(shared, @ptrFromInt(token), tls_buf);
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

    while (shared.registry.pop(io)) |entry| freeEntry(entry);
}

/// Bind the address and run the workers on it. ctx makes it a TLS listener.
fn listenAndServe(config: Config, args: ConnArgs, ctx: ?*const tlz.Context) Error!void {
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
        .args = args,
        .listener = &server,
        .tls = ctx,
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

    log.logSystem(config, .INFO, "listening on {s}:{d} ({s})", .{
        config.ip,
        config.port,
        if (ctx != null) "https/1.1, async" else "async",
    });

    runWorkers(&shared);

    if (shared.failed.load(.acquire)) return Error.ZixHttp1_Async_SetupFailed;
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
    return listenAndServe(config, connArgs(config, handler), null);
}

/// Listen on config.ip:config.port and serve https/1.1 until the io cancels
/// runTls(). TLS 1.3, or TLS 1.2 as a fallback.
///
/// Note:
/// - Every open connection is shut down before runTls() returns, also one in the
///   middle of a request.
/// - A failed accept is logged and never ends the server.
/// - config.response_cache and config.handler_timeout_ms do not apply over TLS.
/// - config.compress does: a body that mixes a secret with request input leaks
///   through its size (BREACH), send that one with send(), not sendNegotiated().
///
/// Param:
/// config - Config (server configuration)
/// handler - HandlerFn (top-level handler)
/// ctx - *const tlz.Context (borrowed, must outlive the server)
///
/// Return:
/// - void when the io cancels runTls() or the listener is shut down
/// - Error.ZixHttp1_Async_ResolveFailed when config.ip is not usable
/// - Error.ZixHttp1_Async_ListenFailed when bind or listen fails
/// - Error.ZixHttp1_Async_SetupFailed when connections cannot be watched
pub fn runTls(config: Config, handler: HandlerFn, ctx: *const tlz.Context) Error!void {
    var args = connArgs(config, handler);
    args.cache_response = false;

    return listenAndServe(config, args, ctx);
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

const writer = @import("../writer.zig");

const posix_only = builtin.target.os.tag != .windows;

const CERT_PATH = "examples/certs/ecdsa_p256_cert.pem";
const KEY_PATH = "examples/certs/ecdsa_p256_key.pem";

/// How long a TLS test client waits for the server, in milliseconds.
const TLS_WAIT_MS: u32 = 3000;

/// Workers of a TLS TestServer, fewer than the busy connections some tests open.
const TEST_WORKERS: usize = 2;

/// Most descriptors FdFiller takes, so the fill stays bounded.
const FILL_MAX: usize = 1024;

/// The certificate covers localhost only.
const TLS_REQUEST = "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n";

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

fn testContext() !tlz.Context {
    return tlz.Context.init(std.testing.allocator, std.testing.io, .{
        .cert_path = CERT_PATH,
        .key_path = KEY_PATH,
    });
}

/// Read one whole TLS record inside TLS_WAIT_MS per read.
fn testReadRecord(fd: std.posix.fd_t, buf: []u8) ![]const u8 {
    var got: usize = 0;
    var total: usize = 5;

    while (got < total) {
        const ready = try socket_poll.waitReady(fd, socket_poll.READABLE, TLS_WAIT_MS);
        if (!ready) return error.TestNoAnswer;

        const count = try std.posix.read(fd, buf[got..total]);
        if (count == 0) return error.TestClosed;

        got += count;
        if (got == 5) total = 5 + @as(usize, std.mem.readInt(u16, buf[3..5], .big));
    }

    return buf[0..total];
}

/// A TLS 1.3 client on a connected stream, handshake done.
const TlsClient = struct {
    fd: std.posix.fd_t,
    finished: tlz.Client.FinishResult,

    fn connect(stream: std.Io.net.Stream) !TlsClient {
        const fd = stream.socket.handle;

        var hello_buf: [512]u8 = undefined;
        const started = try tlz.Client.start(.{
            .client_random = @splat(0x11),
            .ephemeral_secret = @splat(0x42),
            }, &hello_buf);
        var state = started.state;

        var hello: [600]u8 = undefined;
        hello[0] = @intFromEnum(tlz.ContentType.HANDSHAKE);
        std.mem.writeInt(u16, hello[1..3], 0x0303, .big);
        std.mem.writeInt(u16, hello[3..5], @intCast(started.client_hello.len), .big);
        @memcpy(hello[5..][0..started.client_hello.len], started.client_hello);
        try writer.writeAllDirectFD(fd, hello[0 .. 5 + started.client_hello.len]);

        var flight: [4096]u8 = undefined;
        var flight_len: usize = 0;
        for (0..3) |_| {
            const rec = try testReadRecord(fd, flight[flight_len..]);
            flight_len += rec.len;
        }

        var fin_buf: [256]u8 = undefined;
        const finished = try tlz.Client.finish(&state, flight[0..flight_len], &fin_buf);
        try writer.writeAllDirectFD(fd, finished.client_finished);

        return .{
            .fd = fd,
            .finished = finished,
        };
    }

    fn send(self: *TlsClient, plaintext: []const u8) !void {
        var sealed: [1024]u8 = undefined;
        const cipher = self.finished.connection.writeAppData(plaintext, &sealed);

        try writer.writeAllDirectFD(self.fd, cipher);
    }

    /// Read one record and decrypt it into plain.
    fn recv(self: *TlsClient, plain: []u8) ![]const u8 {
        var record_buf: [tlz.MAX_RECORD_WIRE]u8 = undefined;
        const rec = try testReadRecord(self.fd, &record_buf);

        return self.finished.connection.readAppData(rec, plain);
    }
};

/// Handshake, send one request, and expect one 200 answer.
fn testTlsExchange(stream: std.Io.net.Stream) !void {
    var client = try TlsClient.connect(stream);
    try client.send(TLS_REQUEST);

    var plain: [1024]u8 = undefined;
    const answer = try client.recv(&plain);

    try std.testing.expect(std.mem.startsWith(u8, answer, "HTTP/1.1 200"));
}

/// Larger than several TLS records, smaller than what a worker may stage.
const BIG_BODY_LEN: usize = 100_000;

fn bigHandler(_: *Request, res: *Response, _: *Context) anyerror!void {
    const body = try std.heap.smp_allocator.alloc(u8, BIG_BODY_LEN);
    defer std.heap.smp_allocator.free(body);
    @memset(body, 'b');

    try res.send(body);
}

/// Above compression_min_size, and one record when sent plain.
const COMPRESS_BODY_LEN: usize = 4000;

const GZIP_REQUEST =
    "GET / HTTP/1.1\r\nHost: localhost\r\nAccept-Encoding: gzip\r\n\r\n";

fn compressHandler(req: *Request, res: *Response, _: *Context) anyerror!void {
    const body: [COMPRESS_BODY_LEN]u8 = @splat('c');

    try res.sendNegotiated(req, &body);
}

fn streamHandler(req: *Request, _: *Response, _: *Context) anyerror!void {
    writer.beginStream();
    try writer.writeAllFD(req.fd, "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\n");
    try writer.writeAllFD(req.fd, "data: hello\n\n");
}

/// Handshake with TLS 1.2, request the big body, and count what arrives.
fn testBigOverTls12(stream: std.Io.net.Stream) !usize {
    const fd = stream.socket.handle;

    var hello_buf: [256]u8 = undefined;
    const started = tlz.Client12.start(.{
        .client_random = @splat(0x11),
        .ephemeral_secret = @splat(0x42),
    }, &hello_buf);
    var state = started.state;

    var head: [5]u8 = "\x16\x03\x03\x00\x00".*;
    std.mem.writeInt(u16, head[3..5], @intCast(started.client_hello.len), .big);
    try writer.writeAllDirectFD(fd, &head);
    try writer.writeAllDirectFD(fd, started.client_hello);

    var record_buf: [tlz.MAX_RECORD_WIRE]u8 = undefined;
    const flight = try testReadRecord(fd, &record_buf);

    var out: [256]u8 = undefined;
    const finished = try tlz.Client12.finish(&state, flight, &out);
    var client = finished.connection;
    try writer.writeAllDirectFD(fd, finished.to_send);

    // ChangeCipherSpec, then the server Finished.
    _ = try testReadRecord(fd, &record_buf);
    const server_finished = try testReadRecord(fd, &record_buf);
    try client.verifyServerFinished(server_finished, finished.expected_server_finished);

    var sealed: [256]u8 = undefined;
    try writer.writeAllDirectFD(fd, client.writeAppData(TLS_REQUEST, &sealed));

    var body_len: usize = 0;
    while (body_len < BIG_BODY_LEN) {
        const rec = try testReadRecord(fd, &record_buf);
        var plain: [tlz.MAX_PLAINTEXT]u8 = undefined;
        const got = try client.readAppData(rec, &plain);

        body_len += std.mem.count(u8, got, "b");
    }

    return body_len;
}

/// One TLS exchange on a fresh server: the whole answer of compressHandler.
fn testCompressAnswer(compress_on: bool, request: []const u8, plain: []u8) ![]const u8 {
    var server: TestServer = undefined;
    try server.startTlsWith(compressHandler, compress_on);

    const stream = try testConnect(server.port);
    const answer = testTlsRequest(stream, request, plain);
    stream.close(std.testing.io);
    const stopped = server.stop();

    try stopped;

    return answer;
}

fn testTlsRequest(
    stream: std.Io.net.Stream,
    request: []const u8,
    plain: []u8,
) ![]const u8 {
    var client = try TlsClient.connect(stream);
    try client.send(request);

    return client.recv(plain);
}

/// One server on its own io, so a limit or a leak stays inside the test.
const TestServer = struct {
    threaded: std.Io.Threaded,
    logger: Logger,
    port: u16,
    future: std.Io.Future(Error!void),
    /// The TLS identity, set by startTls.
    ctx: ?tlz.Context,

    fn start(self: *TestServer, workers: usize) !void {
        return self.startLimited(workers, .unlimited);
    }

    fn startLimited(self: *TestServer, workers: usize, limit: std.Io.Limit) !void {
        self.ctx = null;

        const config = try self.prepare(workers, limit);
        self.future = try self.threaded.io().concurrent(run, .{ config, okHandler });
    }

    fn startTls(self: *TestServer, handler: HandlerFn) !void {
        return self.startTlsWith(handler, false);
    }

    fn startTlsWith(self: *TestServer, handler: HandlerFn, compress_on: bool) !void {
        self.ctx = try testContext();

        var config = try self.prepare(TEST_WORKERS, .unlimited);
        config.compress = compress_on;
        self.future = try self.threaded.io().concurrent(runTls, .{
            config,
            handler,
            &self.ctx.?,
        });
    }

    fn prepare(self: *TestServer, workers: usize, limit: std.Io.Limit) !Config {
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

        return config;
    }

    fn stop(self: *TestServer) Error!void {
        defer {
            self.threaded.deinit();
            self.logger.deinit();
            if (self.ctx) |*ctx| ctx.deinit();
        }

        return self.future.cancel(self.threaded.io());
    }
};

/// Takes every free descriptor of this process but one, under a lowered
/// soft limit, so the next accept runs out of descriptors.
const FdFiller = struct {
    fds: [FILL_MAX]std.posix.fd_t = undefined,
    count: usize = 0,
    saved: std.posix.rlimit = undefined,

    fn fill(self: *FdFiller, source: std.posix.fd_t) !void {
        self.saved = try std.posix.getrlimit(.NOFILE);

        var lowered = self.saved;
        lowered.cur = @min(self.saved.cur, FILL_MAX);
        try std.posix.setrlimit(.NOFILE, lowered);

        while (self.count < FILL_MAX) {
            const rc = std.posix.system.dup(source);
            switch (std.posix.errno(rc)) {
                .SUCCESS => {},
                .MFILE => break,
                else => return error.TestDupFailed,
            }

            self.fds[self.count] = @intCast(rc);
            self.count += 1;
        }

        if (self.count == 0) return error.TestNoRoom;

        // One slot back, for the client that runs into the limit.
        self.count -= 1;
        _ = std.posix.system.close(self.fds[self.count]);
    }

    fn release(self: *FdFiller) void {
        for (self.fds[0..self.count]) |fd| {
            _ = std.posix.system.close(fd);
        }
        self.count = 0;

        // Best effort: a failed restore only keeps the lowered limit.
        std.posix.setrlimit(.NOFILE, self.saved) catch |err| switch (err) {
            else => {},
        };
    }
};

/// Stops a TestServer on its own thread, so a stop that hangs fails the test
/// instead of blocking it.
const StopProbe = struct {
    done: std.atomic.Value(bool) = .init(false),
    result: Error!void = {},

    fn run(self: *StopProbe, server: *TestServer) void {
        self.result = server.stop();
        self.done.store(true, .release);
    }

    /// Whether the stop returned inside timeout_ms.
    fn doneWithin(self: *const StopProbe, timeout_ms: u32) !bool {
        var waited: u32 = 0;
        while (waited < timeout_ms) : (waited += 10) {
            if (self.done.load(.acquire)) return true;

            try std.testing.io.sleep(.fromMilliseconds(10), .awake);
        }

        return self.done.load(.acquire);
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
        .tls = null,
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

test "zix http1: async, runTls frees the task of a served connection" {
    if (comptime !posix_only) return error.SkipZigTest;

    var server: TestServer = undefined;
    try server.startTls(okHandler);

    const client = try testConnect(server.port);
    const answer = testTlsExchange(client);
    client.close(std.testing.io);

    // This test checks memory only. The stop result has its own test.
    server.stop() catch |err| switch (err) {
        else => {},
    };

    try answer;
}

test "zix http1: async, busy TLS connections do not hold a new one" {
    if (comptime !posix_only) return error.SkipZigTest;

    var server: TestServer = undefined;
    try server.startTls(okHandler);

    // More live connections than the two workers.
    var busy: [4]std.Io.net.Stream = undefined;
    for (&busy) |*stream| stream.* = try testConnect(server.port);
    const client = try testConnect(server.port);
    const answer = testTlsExchange(client);

    // The clients leave first, so a server that waits on them can stop too.
    for (&busy) |stream| stream.close(std.testing.io);
    client.close(std.testing.io);
    const stopped = server.stop();

    try answer;
    try stopped;
}

test "zix http1: async, runTls compresses when compress is on" {
    if (comptime !posix_only) return error.SkipZigTest;

    var plain: [tlz.MAX_PLAINTEXT + 1]u8 = undefined;
    const answer = try testCompressAnswer(true, GZIP_REQUEST, &plain);

    try std.testing.expect(std.mem.find(u8, answer, "Content-Encoding: gzip\r\n") != null);
    try std.testing.expect(answer.len < COMPRESS_BODY_LEN);
}

test "zix http1: async, runTls sends a plain body when compress is off" {
    if (comptime !posix_only) return error.SkipZigTest;

    var plain: [tlz.MAX_PLAINTEXT + 1]u8 = undefined;
    const answer = try testCompressAnswer(false, GZIP_REQUEST, &plain);

    try std.testing.expect(std.mem.find(u8, answer, "Content-Encoding") == null);
}

test "zix http1: async, runTls sends a plain body without Accept-Encoding" {
    if (comptime !posix_only) return error.SkipZigTest;

    var plain: [tlz.MAX_PLAINTEXT + 1]u8 = undefined;
    const answer = try testCompressAnswer(true, TLS_REQUEST, &plain);

    try std.testing.expect(std.mem.find(u8, answer, "Content-Encoding") == null);
}

test "zix http1: async, runTls returns cleanly on cancel" {
    if (comptime !posix_only) return error.SkipZigTest;

    var server: TestServer = undefined;
    try server.startTls(okHandler);

    const client = try testConnect(server.port);
    const answer = testTlsExchange(client);
    client.close(std.testing.io);

    const stopped = server.stop();

    try answer;
    try stopped;
}

test "zix http1: async, runTls keeps accepting after running out of descriptors" {
    if (comptime builtin.target.os.tag != .linux) return error.SkipZigTest;

    var server: TestServer = undefined;
    try server.startTls(okHandler);

    const first = try testConnect(server.port);
    const served = testTlsExchange(first);
    first.close(std.testing.io);
    try std.testing.io.sleep(.fromMilliseconds(20), .awake);

    var filler: FdFiller = .{};
    defer filler.release();
    try filler.fill(std.posix.STDERR_FILENO);

    // This client waits in the kernel backlog: its accept finds no free
    // descriptor, and the server pauses and tries again.
    const pending = try testConnect(server.port);
    try std.testing.io.sleep(.fromMilliseconds(100), .awake);
    filler.release();

    const pending_served = testTlsExchange(pending);
    pending.close(std.testing.io);

    const stopped = server.stop();

    try served;
    try pending_served;
    try stopped;
}

test "zix http1: async, stop shuts down a TLS connection that stays open" {
    if (comptime !posix_only) return error.SkipZigTest;

    var server: TestServer = undefined;
    try server.startTls(okHandler);

    const client = try testConnect(server.port);
    defer client.close(std.testing.io);

    try testTlsExchange(client);

    var probe: StopProbe = .{};
    const thread = try std.Thread.spawn(.{}, StopProbe.run, .{ &probe, &server });
    const stopped_in_time = try probe.doneWithin(2000);

    // A stop that waits on the client returns once the client leaves.
    if (!stopped_in_time) {
        _ = std.posix.system.shutdown(client.socket.handle, std.posix.SHUT.RDWR);
    }
    thread.join();

    try std.testing.expect(stopped_in_time);
    try probe.result;
}

test "zix http1: async, a TLS 1.2 client gets a response past one record" {
    if (comptime !posix_only) return error.SkipZigTest;

    var server: TestServer = undefined;
    try server.startTls(bigHandler);

    const client = try testConnect(server.port);
    const body_len = testBigOverTls12(client);
    client.close(std.testing.io);
    const stopped = server.stop();

    try std.testing.expect(try body_len >= BIG_BODY_LEN);
    try stopped;
}

test "zix http1: async, a TLS stream ends when its handler returns" {
    if (comptime !posix_only) return error.SkipZigTest;

    var server: TestServer = undefined;
    try server.startTls(streamHandler);

    const stream = try testConnect(server.port);
    var client = try TlsClient.connect(stream);
    try client.send(TLS_REQUEST);

    var plain: [1024]u8 = undefined;
    var records: usize = 0;
    const ended = while (records < 8) : (records += 1) {
        _ = client.recv(&plain) catch break true;
    } else false;

    stream.close(std.testing.io);
    try server.stop();

    try std.testing.expect(ended);
}

test "zix http1: async, a slow TLS reader is parked until it takes the rest" {
    if (comptime builtin.target.os.tag != .linux) return error.SkipZigTest;

    var ctx = try testContext();
    defer ctx.deinit();

    var fds: [2]std.posix.fd_t = undefined;
    try pair.open(std.testing.io, &fds);
    defer _ = std.posix.system.close(fds[0]);

    const tiny: c_int = 1;
    try std.posix.setsockopt(
        fds[1],
        std.posix.SOL.SOCKET,
        std.posix.SO.SNDBUF,
        std.mem.asBytes(&tiny),
    );

    var shared: Shared = .{
        .config = testConfig(),
        .args = connArgs(testConfig(), bigHandler),
        .listener = undefined,
        .tls = &ctx,
        .park = try ConnPark.init(),
    };
    defer shared.park.deinit();

    const entry = try std.heap.smp_allocator.create(ConnEntry);
    entry.* = .{
        .fd = fds[1],
        .tls = createTls(&shared, fds[1], &ctx),
    };
    try shared.registry.register(entry, std.testing.io);
    defer closeEntry(&shared, entry);
    try shared.park.watch(fds[1], @intFromPtr(entry));

    const tls_buf = allocTlsBuf(&shared).?;
    defer std.heap.smp_allocator.free(tls_buf);

    // The client runs on its own thread and reads only after a pause.
    const Reader = struct {
        total: usize = 0,
        failed: bool = false,

        fn run(self: *@This(), fd: std.posix.fd_t) void {
            self.read(fd) catch {
                self.failed = true;
            };
        }

        fn read(self: *@This(), fd: std.posix.fd_t) !void {
            var client = try TlsClient.connect(.{ .socket = .{
                .handle = fd,
                .address = undefined,
            } });
            try client.send(TLS_REQUEST);
            try std.testing.io.sleep(.fromMilliseconds(50), .awake);

            while (self.total < BIG_BODY_LEN) {
                var plain: [tlz.MAX_PLAINTEXT + 1]u8 = undefined;
                const got = try client.recv(&plain);
                self.total += std.mem.count(u8, got, "b");
            }
        }
    };
    var reader: Reader = .{};
    const thread = try std.Thread.spawn(.{}, Reader.run, .{ &reader, fds[0] });

    var parked_for_write = false;
    var rounds: usize = 0;
    while (rounds < 2000 and !(parked_for_write and !entry.tls.?.transport.want_out)) {
        const token = try shared.park.wait(100) orelse {
            rounds += 100;
            continue;
        };
        try std.testing.expectEqual(@intFromPtr(entry), token);

        serveOne(&shared, entry, tls_buf);
        if (entry.tls.?.transport.want_out) parked_for_write = true;
        rounds += 1;
    }
    thread.join();

    try std.testing.expect(parked_for_write);
    try std.testing.expect(!reader.failed);
    try std.testing.expect(reader.total >= BIG_BODY_LEN);
}

