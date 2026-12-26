//! ZIX Http2 Grpc dispatch async
//!
//! ### file: src/zix/tcp/http2/grpc/dispatch/async.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Async model: a fixed group of workers serves readable gRPC connections, h2c
//! or TLS, idle ones wait in a ConnPark without a thread.
//!
//! ### note:
//!
//! A handler runs on its worker, so a slow handler or a long server-streaming
//! call holds that worker and the other calls of its connection until it
//! returns. The Router is a comptime type, so the worker is built per Router.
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
const cache = @import("../cache.zig");
const cpu_affinity = @import("../../../../multiplexers/cpu_affinity.zig");
const log = @import("../log.zig");
const process = @import("../mux/process.zig");
const Config = @import("../Config.zig");
const ConnEntry = @import("../ConnEntry.zig");
const ConnPark = @import("../../../../multiplexers/ConnPark.zig");
const ConnRegistry = @import("../ConnRegistry.zig");
const MuxConn = @import("../mux/MuxConn.zig");
const ResponseCache = @import("../../../../utils/cache/ResponseCache.zig");
const ServeOpts = @import("../ServeOpts.zig");
const tls_conn = @import("../../../../multiplexers/tls_conn.zig");
const tls_mux = @import("../tls_mux.zig");
const TlsConn = @import("../tls_mux/TlsConn.zig");

// --------------------------------------------------------- //
// Private:

/// How often an idle worker wakes to check for a stop, in milliseconds.
const WAKE_INTERVAL_MS: u31 = 250;

/// Pause before the next accept when descriptors or memory ran out.
const ACCEPT_PAUSE_MS: u32 = 10;

/// One sealed close_notify record.
const CLOSE_NOTIFY_SIZE: usize = 64;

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
    opts: ServeOpts,
    listener: *std.Io.net.Server,
    /// The identity of a TLS listener, null for cleartext
    tls: ?*const tlz.Context,
    park: ConnPark,
    registry: ConnRegistry = .{},
    stopping: std.atomic.Value(bool) = .init(false),
    failed: std.atomic.Value(bool) = .init(false),
    /// Set when a worker ends the server on its own.
    ended: std.Io.Event = .unset,
};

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

/// Worker count: config.workers, or one per usable CPU when 0.
fn workerCount(workers: usize) usize {
    if (workers != 0) return workers;

    return cpu_affinity.availableCpuCount();
}

/// Best effort: a kernel that rejects TCP_NODELAY still serves the call.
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

/// Make fd non-blocking, as the mux reads until the socket would block.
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

/// Free a connection that is in no registry, then close its socket.
fn freeEntry(entry: *ConnEntry) void {
    const fd = entry.fd;

    entry.conn.deinit();
    std.heap.smp_allocator.destroy(entry);
    _ = std.posix.system.close(fd);
}

/// Close a connection this worker holds.
fn closeEntry(shared: *Shared, entry: *ConnEntry) void {
    shared.registry.deregister(entry, shared.config.io);
    freeEntry(entry);
}

/// The state a fresh connection is served with, null when out of memory.
fn createConn(shared: *Shared, fd: std.posix.fd_t) ?ConnEntry.Conn {
    const io = shared.config.io;

    if (shared.tls) |ctx| {
        const conn = TlsConn.create(io, fd, ctx, shared.opts) orelse return null;
        conn.transport.stage_max = tls_conn.PARKED_STAGE_MAX;

        return .{ .TLS = conn };
    }

    const conn = MuxConn.init(fd, shared.opts, io) catch |err| switch (err) {
        error.ZixHttp2_GrpcMuxConn_OutOfMemory => return null,
    };

    return .{ .CLEARTEXT = conn };
}

/// Register an accepted connection and park it until its first byte.
fn admit(shared: *Shared, stream: std.Io.net.Stream) void {
    const io = shared.config.io;
    const fd = stream.socket.handle;

    if (!setNonBlock(fd)) {
        log.logSystem(shared.config, .WARN, "connection dropped: not non-blocking", .{});
        stream.close(io);

        return;
    }

    setNoDelay(fd);

    const conn = createConn(shared, fd) orelse {
        stream.close(io);

        return;
    };

    const entry = std.heap.smp_allocator.create(ConnEntry) catch |err| switch (err) {
        error.OutOfMemory => {
            conn.deinit();
            stream.close(io);

            return;
        },
    };
    entry.* = .{
        .fd = fd,
        .conn = conn,
    };

    shared.registry.register(entry, io) catch |err| switch (err) {
        error.ZixHttp2_GrpcConnRegistry_Closed => return freeEntry(entry),
    };

    // Past a successful watch another worker may already own the entry.
    shared.park.watch(fd, @intFromPtr(entry)) catch |err| {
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

/// Say goodbye to a TLS peer, then close. A handshake that never finished is
/// logged at DEBUG, not WARN, because a scanner on a public port would flood the
/// log.
fn endTls(shared: *Shared, entry: *ConnEntry, conn: *TlsConn) void {
    const transport = &conn.transport;

    if (!transport.tls.established) {
        log.logSystem(shared.config, .DEBUG, "tls handshake not finished", .{});
    } else if (!transport.want_out) {
        // Best effort: the peer may be gone already.
        var close_buf: [CLOSE_NOTIFY_SIZE]u8 = undefined;
        _ = transport.sendRaw(transport.tls.closeNotify(&close_buf));
    }

    closeEntry(shared, entry);
}

/// Park a served TLS connection: for room to write while an answer is still
/// staged, for the next request otherwise.
fn parkTls(shared: *Shared, entry: *ConnEntry, conn: *TlsConn) void {
    const token = @intFromPtr(entry);
    const parked = if (conn.transport.want_out)
        shared.park.rearmWritable(entry.fd, token)
    else
        shared.park.rearm(entry.fd, token);

    // Past a successful park another worker may already own the entry.
    parked catch |err| {
        log.logSystem(shared.config, .WARN, "connection dropped: {s}", .{@errorName(err)});
        closeEntry(shared, entry);
    };
}

/// The worker for one Router. A group task takes a plain function, so the
/// comptime Router is bound here instead of passed as an argument.
fn Worker(comptime RouterType: type) type {
    return struct {
        /// Flush what is staged, then read and serve.
        ///
        /// Return:
        /// - bool (false when the connection must close)
        fn serveTls(conn: *TlsConn) bool {
            const transport = &conn.transport;

            if (!transport.flush()) return false;
            if (transport.want_out) return true;
            if (transport.wclose) return false;

            if (!tls_mux.onReadable(RouterType, conn)) return false;

            return transport.want_out or !transport.wclose;
        }

        /// Serve what a readable h2c connection sent, then park or close it.
        fn serveCleartext(shared: *Shared, entry: *ConnEntry, conn: *MuxConn) void {
            switch (process.onReadable(RouterType, conn)) {
                .close => closeEntry(shared, entry),
                .keep_alive => shared.park.rearm(entry.fd, @intFromPtr(entry)) catch |err| {
                    log.logSystem(
                        shared.config,
                        .WARN,
                        "connection dropped: {s}",
                        .{@errorName(err)},
                    );
                    closeEntry(shared, entry);
                },
            }
        }

        /// Serve a ready connection, then park or close it.
        fn serveOne(shared: *Shared, entry: *ConnEntry) void {
            switch (entry.conn) {
                .CLEARTEXT => |conn| serveCleartext(shared, entry, conn),
                .TLS => |conn| {
                    if (!serveTls(conn)) return endTls(shared, entry, conn);

                    parkTls(shared, entry, conn);
                },
            }
        }

        fn main(shared: *Shared) void {
            // Per-worker response cache, cleartext only. It lives on the worker
            // stack, so the pointer installed for this thread stays valid until it
            // returns.
            var resp_cache: ?ResponseCache = null;
            if (shared.tls == null) {
                cache.installWorker(&resp_cache, std.heap.smp_allocator, shared.opts);
            }
            defer cache.uninstallWorker(&resp_cache);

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
        fn runAll(shared: *Shared) void {
            const io = shared.config.io;

            var group: std.Io.Group = .init;
            const wanted = workerCount(shared.config.workers);
            var spawned: usize = 0;
            while (spawned < wanted) : (spawned += 1) {
                group.concurrent(io, main, .{shared}) catch |err| switch (err) {
                    error.ConcurrencyUnavailable => break,
                };
            }

            if (spawned == 0) {
                // An io without concurrency: this thread is the only worker.
                main(shared);
            } else {
                shared.ended.wait(io) catch |err| switch (err) {
                    // The caller cancels run(): the normal way to stop the server.
                    error.Canceled => {},
                };
            }

            // A worker in the middle of a connection sees EOF, one blocked in
            // accept is canceled, an idle one sees the flag at its next wake.
            shared.stopping.store(true, .release);
            shared.registry.shutdownAll(io);
            group.cancel(io);

            while (shared.registry.pop(io)) |entry| freeEntry(entry);
        }
    };
}

/// Bind the address and run the workers on it. ctx makes it a TLS listener.
fn listenAndServe(
    comptime RouterType: type,
    config: Config,
    ctx: ?*const tlz.Context,
) Error!void {
    const io = config.io;
    const address = std.Io.net.IpAddress.resolve(
        io,
        config.ip,
        config.port,
    ) catch |err| switch (err) {
        else => return Error.ZixHttp2_GrpcAsync_ResolveFailed,
    };
    var server = address.listen(io, .{
        .mode = .stream,
        .reuse_address = true,
        .kernel_backlog = config.kernel_backlog,
    }) catch |err| switch (err) {
        else => return Error.ZixHttp2_GrpcAsync_ListenFailed,
    };
    defer server.deinit(io);

    const park = ConnPark.init() catch |err| {
        log.logSystem(config, .ERROR, "connections cannot be watched ({s})", .{@errorName(err)});

        return Error.ZixHttp2_GrpcAsync_SetupFailed;
    };

    var shared: Shared = .{
        .config = config,
        .opts = config.serveOpts(),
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

        return Error.ZixHttp2_GrpcAsync_SetupFailed;
    };

    log.logSystem(config, .INFO, "listening on {s}:{d} ({s})", .{
        config.ip,
        config.port,
        if (ctx != null) "grpc TLS, async" else "async",
    });

    Worker(RouterType).runAll(&shared);

    if (shared.failed.load(.acquire)) return Error.ZixHttp2_GrpcAsync_SetupFailed;
}

// --------------------------------------------------------- //
// Public:

/// ZIX Http2 Grpc async dispatch error
pub const Error = error {
    ZixHttp2_GrpcAsync_ResolveFailed,
    ZixHttp2_GrpcAsync_ListenFailed,
    /// The park could not be created or failed, or the target has none
    ZixHttp2_GrpcAsync_SetupFailed,
};

/// Listen on config.ip:config.port and serve until the io cancels run().
///
/// Note:
/// - A fixed group of config.workers serves readable connections. An idle
///   connection waits in the park and holds no thread.
/// - Every open connection is shut down before run() returns, also one in the
///   middle of a call.
/// - A failed accept is logged and never ends the server. Out of descriptors
///   or memory, the next accept waits ACCEPT_PAUSE_MS.
///
/// Param:
/// RouterType - type (a Router, carrying route_slice and dispatch)
/// config - Config (server configuration)
///
/// Return:
/// - void when the io cancels run() or the listener is shut down
/// - Error.ZixHttp2_GrpcAsync_ResolveFailed when config.ip does not resolve
/// - Error.ZixHttp2_GrpcAsync_ListenFailed when the address cannot be bound
/// - Error.ZixHttp2_GrpcAsync_SetupFailed when connections cannot be watched
pub fn run(comptime RouterType: type, config: Config) Error!void {
    return listenAndServe(RouterType, config, null);
}

/// Listen on config.ip:config.port and serve gRPC over TLS until the io cancels
/// runTls(). TLS 1.3, or TLS 1.2 as a fallback, ALPN h2 required.
///
/// Note:
/// - A fixed group of config.workers serves readable connections. An idle
///   connection waits in the park and holds no thread.
/// - Every open connection is shut down before runTls() returns, also one in the
///   middle of a call.
/// - A failed accept is logged and never ends the server. Out of descriptors
///   or memory, the next accept waits ACCEPT_PAUSE_MS.
///
/// Param:
/// RouterType - type (a Router, carrying route_slice and dispatch)
/// config - Config (server configuration)
/// ctx - *const tlz.Context (borrowed, must outlive the server)
///
/// Return:
/// - void when the io cancels runTls() or the listener is shut down
/// - Error.ZixHttp2_GrpcAsync_ResolveFailed when config.ip does not resolve
/// - Error.ZixHttp2_GrpcAsync_ListenFailed when the address cannot be bound
/// - Error.ZixHttp2_GrpcAsync_SetupFailed when connections cannot be watched
pub fn runTls(comptime RouterType: type, config: Config, ctx: *const tlz.Context) Error!void {
    return listenAndServe(RouterType, config, ctx);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const builtin = @import("builtin");
const frame = @import("../../frame.zig");
const pair = @import("../../../../utils/socket/pair.zig");
const socket_poll = @import("../../../../utils/socket/poll.zig");
const Logger = @import("../../../../logger/Logger.zig");
const router = @import("../router.zig");
const writer = @import("../../writer.zig");
const Context = @import("../Context.zig");
const Header = @import("../../hpack/Header.zig");
const HpackDecoder = @import("../../hpack/HpackDecoder.zig");
const HpackEncoder = @import("../../hpack/HpackEncoder.zig");
const Request = @import("../Request.zig");
const Response = @import("../Response.zig");

const CERT_PATH = "examples/certs/ecdsa_p256_cert.pem";
const KEY_PATH = "examples/certs/ecdsa_p256_key.pem";

/// How long a TLS test client waits for the server, in milliseconds.
const TLS_WAIT_MS: u32 = 3000;

/// Handler calls seen by okHandler.
var ok_calls: usize = 0;

fn okHandler(_: *Request, res: *Response, _: *Context) anyerror!void {
    ok_calls += 1;

    try res.finish(.OK, "");
}

const TestRouter = router.Router(&[_]router.Route{
    .{
        .path = "/svc.Svc/Method",
        .handler = okHandler,
    },
});

fn testConfig() Config {
    return .{
        .io = std.testing.io,
        .ip = "127.0.0.1",
        .port = 0,
        .dispatch_model = .ASYNC,
    };
}

fn isLinux() bool {
    if (comptime builtin.target.os.tag == .linux) return true;

    std.log.info("this test drives a Linux socket pair, test skipped", .{});

    return false;
}

/// Write one complete frame the way a client would.
fn writeFrameTo(
    fd: std.posix.fd_t,
    frame_type: u8,
    flags: u8,
    sid: u31,
    payload: []const u8,
) !void {
    var buf: [frame.FRAME_HEADER_LEN]u8 = undefined;
    frame.encodeFrameHeader(&buf, .{
        .length = @intCast(payload.len),
        .frame_type = frame_type,
        .flags = flags,
        .stream_id = sid,
    });

    try writer.writeAllDirectFD(fd, &buf);
    if (payload.len > 0) try writer.writeAllDirectFD(fd, payload);
}

/// Read until EOF and count the grpc-status 0 trailers on stream 1.
fn countStatusOk(fd: std.posix.fd_t, buf: []u8) usize {
    var total: usize = 0;
    while (total < buf.len) {
        const got = std.posix.read(fd, buf[total..]) catch break;
        if (got == 0) break;

        total += got;
    }

    return statusOkCount(buf[0..total]);
}

/// Count the grpc-status 0 trailers on stream 1 in the bytes read so far.
fn statusOkCount(buf: []const u8) usize {
    const total = buf.len;

    var decoder = HpackDecoder.init();
    var count: usize = 0;
    var pos: usize = 0;

    while (pos + frame.FRAME_HEADER_LEN <= total) {
        const header = frame.parseFrameHeader(buf[pos..][0..frame.FRAME_HEADER_LEN]);
        pos += frame.FRAME_HEADER_LEN;
        if (pos + header.length > total) break;

        const payload = buf[pos..][0..header.length];
        pos += header.length;

        if (header.frame_type != frame.FRAME_TYPE_HEADERS) continue;
        if (header.stream_id != 1) continue;

        var headers: [frame.MAX_HEADERS]Header = undefined;
        var scratch: [256]u8 = undefined;
        const decoded = decoder.decode(payload, &headers, &scratch) catch continue;

        for (headers[0..decoded]) |entry| {
            const is_ok =
                std.mem.eql(u8, entry.name, "grpc-status") and
                std.mem.eql(u8, entry.value, "0");
            if (is_ok) count += 1;
        }
    }

    return count;
}


const posix_only = builtin.target.os.tag != .windows;

/// Most descriptors FdFiller takes, so the fill stays bounded.
const FILL_MAX: usize = 1024;

/// Workers of a TestServer, fewer than the busy connections some tests open.
const TEST_WORKERS: usize = 2;

/// run() bound to TestRouter, since a comptime Router cannot pass through
/// io.concurrent.
fn runTestRouter(config: Config) Error!void {
    return run(TestRouter, config);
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

/// Send the preface, SETTINGS, and one unary call on stream 1, then expect
/// grpc-status 0 inside three seconds.
fn testExchange(client: std.Io.net.Stream) !void {
    const fd = client.socket.handle;

    var block: [128]u8 = undefined;
    var encoder = HpackEncoder.init(&block);
    try encoder.writeHeader(":method", "POST");
    try encoder.writeHeader(":path", "/svc.Svc/Method");

    const empty_message = [_]u8{ 0, 0, 0, 0, 0 };

    try writer.writeAllDirectFD(fd, frame.PREFACE);
    try writeFrameTo(fd, frame.FRAME_TYPE_SETTINGS, 0, 0, "");
    try writeFrameTo(fd, frame.FRAME_TYPE_HEADERS, frame.FLAG_END_HEADERS, 1, encoder.encoded());
    try writeFrameTo(fd, frame.FRAME_TYPE_DATA, frame.FLAG_END_STREAM, 1, &empty_message);

    var buf: [8192]u8 = undefined;
    var total: usize = 0;
    var round: usize = 0;

    while (round < 30) : (round += 1) {
        if (!try socket_poll.waitReady(fd, socket_poll.READABLE, 100)) continue;

        const got = try std.posix.read(fd, buf[total..]);
        if (got == 0) return error.TestClosed;

        total += got;
        if (statusOkCount(buf[0..total]) >= 1) return;
        if (total == buf.len) return error.TestNoRoom;
    }

    return error.TestNoAnswer;
}

/// runTls() bound to TestRouter, for the same reason.
fn runTestRouterTls(config: Config, ctx: *const tlz.Context) Error!void {
    return runTls(TestRouter, config, ctx);
}

fn testContext() !tlz.Context {
    return tlz.Context.init(std.testing.allocator, std.testing.io, .{
        .cert_path = CERT_PATH,
        .key_path = KEY_PATH,
        .alpn = &.{.H2},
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
            .alpn = &.{.H2},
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

    /// Send the preface, SETTINGS, and one unary call on stream 1.
    fn sendCall(self: *TlsClient) !void {
        var block: [128]u8 = undefined;
        var encoder = HpackEncoder.init(&block);
        try encoder.writeHeader(":method", "POST");
        try encoder.writeHeader(":path", "/svc.Svc/Method");
        const head = encoder.encoded();

        var plain: [256]u8 = undefined;
        @memcpy(plain[0..frame.PREFACE.len], frame.PREFACE);
        var len: usize = frame.PREFACE.len;

        frame.encodeFrameHeader(plain[len..][0..frame.FRAME_HEADER_LEN], .{
            .length = 0,
            .frame_type = frame.FRAME_TYPE_SETTINGS,
            .flags = 0,
            .stream_id = 0,
        });
        len += frame.FRAME_HEADER_LEN;

        frame.encodeFrameHeader(plain[len..][0..frame.FRAME_HEADER_LEN], .{
            .length = @intCast(head.len),
            .frame_type = frame.FRAME_TYPE_HEADERS,
            .flags = frame.FLAG_END_HEADERS,
            .stream_id = 1,
        });
        len += frame.FRAME_HEADER_LEN;
        @memcpy(plain[len..][0..head.len], head);
        len += head.len;

        const empty_message = [_]u8{ 0, 0, 0, 0, 0 };
        frame.encodeFrameHeader(plain[len..][0..frame.FRAME_HEADER_LEN], .{
            .length = empty_message.len,
            .frame_type = frame.FRAME_TYPE_DATA,
            .flags = frame.FLAG_END_STREAM,
            .stream_id = 1,
        });
        len += frame.FRAME_HEADER_LEN;
        @memcpy(plain[len..][0..empty_message.len], &empty_message);
        len += empty_message.len;

        var sealed: [512]u8 = undefined;
        const cipher = self.finished.connection.writeAppData(plain[0..len], &sealed);
        try writer.writeAllDirectFD(self.fd, cipher);
    }

    /// Read records until one grpc-status 0 arrived.
    fn expectStatus(self: *TlsClient) !void {
        var plain: [8192]u8 = undefined;
        var plain_len: usize = 0;

        while (statusOkCount(plain[0..plain_len]) == 0) {
            var record_buf: [4096]u8 = undefined;
            const rec = try testReadRecord(self.fd, &record_buf);
            const got = try self.finished.connection.readAppData(rec, plain[plain_len..]);

            plain_len += got.len;
        }
    }
};

/// Handshake, send one unary call on stream 1, and expect one grpc-status 0.
fn testTlsExchange(stream: std.Io.net.Stream) !void {
    var client = try TlsClient.connect(stream);
    try client.sendCall();

    try client.expectStatus();
}

/// One server on its own io, so a limit or a leak stays inside the test.
const TestServer = struct {
    threaded: std.Io.Threaded,
    logger: Logger,
    port: u16,
    future: std.Io.Future(Error!void),
    /// The TLS identity, set by startTls.
    ctx: ?tlz.Context,

    fn start(self: *TestServer) !void {
        self.ctx = null;

        const config = try self.prepare();
        self.future = try self.threaded.io().concurrent(runTestRouter, .{config});
    }

    fn startTls(self: *TestServer) !void {
        self.ctx = try testContext();

        const config = try self.prepare();
        self.future = try self.threaded.io().concurrent(runTestRouterTls, .{
            config,
            &self.ctx.?,
        });
    }

    fn prepare(self: *TestServer) !Config {
        self.threaded = .init(std.testing.allocator, .{
            .async_limit = .limited(2),
        });
        self.logger = try Logger.init(std.testing.allocator, .{});
        self.port = try testFreePort();

        var config = testConfig();
        config.io = self.threaded.io();
        config.port = self.port;
        config.logger = &self.logger;
        config.workers = TEST_WORKERS;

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

/// Send the preface, SETTINGS, and one unary call on stream 1 to the server end.
fn writeUnaryCall(fd: std.posix.fd_t) !void {
    var block: [128]u8 = undefined;
    var encoder = HpackEncoder.init(&block);
    try encoder.writeHeader(":method", "POST");
    try encoder.writeHeader(":path", "/svc.Svc/Method");

    const empty_message = [_]u8{ 0, 0, 0, 0, 0 };

    try writer.writeAllDirectFD(fd, frame.PREFACE);
    try writeFrameTo(fd, frame.FRAME_TYPE_SETTINGS, 0, 0, "");
    try writeFrameTo(fd, frame.FRAME_TYPE_HEADERS, frame.FLAG_END_HEADERS, 1, encoder.encoded());
    try writeFrameTo(fd, frame.FRAME_TYPE_DATA, frame.FLAG_END_STREAM, 1, &empty_message);
}

/// Read until one grpc-status 0 arrived, inside three seconds.
fn expectStatusOk(fd: std.posix.fd_t) !void {
    var buf: [8192]u8 = undefined;
    var total: usize = 0;
    var round: usize = 0;

    while (round < 30) : (round += 1) {
        if (!try socket_poll.waitReady(fd, socket_poll.READABLE, 100)) continue;

        const got = try std.posix.read(fd, buf[total..]);
        if (got == 0) return error.TestClosed;

        total += got;
        if (statusOkCount(buf[0..total]) >= 1) return;
        if (total == buf.len) return error.TestNoRoom;
    }

    return error.TestNoAnswer;
}

/// A Shared for serveOne alone: no listener, no workers.
fn testShared(park: ConnPark) Shared {
    return .{
        .config = testConfig(),
        .opts = .{},
        .listener = undefined,
        .tls = null,
        .park = park,
    };
}

/// A registered, parked connection on the server end of a socket pair.
fn testEntry(shared: *Shared, fd: std.posix.fd_t) !*ConnEntry {
    if (!setNonBlock(fd)) return error.TestNotNonBlocking;

    const entry = try std.heap.smp_allocator.create(ConnEntry);
    errdefer std.heap.smp_allocator.destroy(entry);

    entry.* = .{
        .fd = fd,
        .conn = .{ .CLEARTEXT = try MuxConn.init(fd, .{}, std.testing.io) },
    };

    try shared.registry.register(entry, std.testing.io);
    try shared.park.watch(fd, @intFromPtr(entry));

    return entry;
}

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

test "zix http2 grpc: async, acceptAction stops on cancel and a closed listener" {
    try std.testing.expectEqual(AcceptAction.STOP, acceptAction(error.Canceled));
    try std.testing.expectEqual(AcceptAction.STOP, acceptAction(error.SocketNotListening));
}

test "zix http2 grpc: async, acceptAction pauses when descriptors or memory run out" {
    try std.testing.expectEqual(AcceptAction.PAUSE, acceptAction(error.ProcessFdQuotaExceeded));
    try std.testing.expectEqual(AcceptAction.PAUSE, acceptAction(error.SystemFdQuotaExceeded));
    try std.testing.expectEqual(AcceptAction.PAUSE, acceptAction(error.SystemResources));
}

test "zix http2 grpc: async, acceptAction retries after an aborted connection" {
    try std.testing.expectEqual(AcceptAction.RETRY, acceptAction(error.ConnectionAborted));
}

test "zix http2 grpc: async, run with an unresolvable ip is ResolveFailed" {
    var config = testConfig();
    config.ip = "not-an-ip";

    try std.testing.expectError(Error.ZixHttp2_GrpcAsync_ResolveFailed, run(TestRouter, config));
}

test "zix http2 grpc: async, run frees the task of a served connection" {
    if (comptime !posix_only) return error.SkipZigTest;

    var server: TestServer = undefined;
    try server.start();

    const client = try testConnect(server.port);
    const answer = testExchange(client);
    client.close(std.testing.io);

    // This test checks memory only. The stop result has its own test.
    server.stop() catch |err| switch (err) {
        else => {},
    };

    try answer;
}

test "zix http2 grpc: async, busy connections do not hold a new one" {
    if (comptime !posix_only) return error.SkipZigTest;

    var server: TestServer = undefined;
    try server.start();

    // More live connections than the two async slots of the test io.
    var busy: [4]std.Io.net.Stream = undefined;
    for (&busy) |*stream| stream.* = try testConnect(server.port);
    const client = try testConnect(server.port);
    const answer = testExchange(client);

    // The clients leave first, so a server that waits on them can stop too.
    for (&busy) |stream| stream.close(std.testing.io);
    client.close(std.testing.io);
    const stopped = server.stop();

    try answer;
    try stopped;
}

test "zix http2 grpc: async, run returns cleanly on cancel" {
    if (comptime !posix_only) return error.SkipZigTest;

    var server: TestServer = undefined;
    try server.start();

    const client = try testConnect(server.port);
    const answer = testExchange(client);
    client.close(std.testing.io);

    const stopped = server.stop();

    try answer;
    try stopped;
}

test "zix http2 grpc: async, run keeps accepting after running out of descriptors" {
    if (!isLinux()) return;

    var server: TestServer = undefined;
    try server.start();

    const first = try testConnect(server.port);
    const served = testExchange(first);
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

    const pending_served = testExchange(pending);
    pending.close(std.testing.io);

    const later = try testConnect(server.port);
    const answer = testExchange(later);

    // The clients leave first, so a server that waits on them can stop too.
    later.close(std.testing.io);
    const stopped = server.stop();

    try served;
    try pending_served;
    try answer;
    try stopped;
}

test "zix http2 grpc: async, workerCount keeps a set count" {
    try std.testing.expectEqual(@as(usize, 3), workerCount(3));
}

test "zix http2 grpc: async, workerCount of 0 falls back to the CPU count" {
    try std.testing.expect(workerCount(0) >= 1);
}

test "zix http2 grpc: async, setNonBlock makes an empty read would block" {
    if (!isLinux()) return;

    var fds: [2]std.posix.fd_t = undefined;
    try pair.open(std.testing.io, &fds);
    defer _ = std.posix.system.close(fds[1]);
    defer _ = std.posix.system.close(fds[0]);

    try std.testing.expect(setNonBlock(fds[1]));

    var buf: [1]u8 = undefined;

    try std.testing.expectError(error.WouldBlock, std.posix.read(fds[1], &buf));
}

test "zix http2 grpc: async, serveOne answers a call and parks the connection" {
    if (!isLinux()) return;

    var fds: [2]std.posix.fd_t = undefined;
    try pair.open(std.testing.io, &fds);
    defer _ = std.posix.system.close(fds[0]);

    var shared = testShared(try ConnPark.init());
    defer shared.park.deinit();

    const entry = try testEntry(&shared, fds[1]);
    defer closeEntry(&shared, entry);

    try writeUnaryCall(fds[0]);
    Worker(TestRouter).serveOne(&shared, entry);

    try expectStatusOk(fds[0]);
    try std.testing.expectEqual(@as(?*ConnEntry, entry), shared.registry.first);
}

test "zix http2 grpc: async, serveOne closes a connection the peer hung up" {
    if (!isLinux()) return;

    var fds: [2]std.posix.fd_t = undefined;
    try pair.open(std.testing.io, &fds);
    defer _ = std.posix.system.close(fds[0]);

    var shared = testShared(try ConnPark.init());
    defer shared.park.deinit();

    const entry = try testEntry(&shared, fds[1]);

    try writeUnaryCall(fds[0]);
    _ = std.os.linux.shutdown(fds[0], std.os.linux.SHUT.WR);
    Worker(TestRouter).serveOne(&shared, entry);

    var buf: [8192]u8 = undefined;

    try std.testing.expectEqual(@as(usize, 1), countStatusOk(fds[0], &buf));
    try std.testing.expectEqual(@as(?*ConnEntry, null), shared.registry.first);
}

test "zix http2 grpc: async, stop shuts down a connection that stays open" {
    if (comptime !posix_only) return error.SkipZigTest;

    var server: TestServer = undefined;
    try server.start();

    const client = try testConnect(server.port);
    defer client.close(std.testing.io);

    try testExchange(client);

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

test "zix http2 grpc: async, runTls frees the task of a served connection" {
    if (comptime !posix_only) return error.SkipZigTest;

    var server: TestServer = undefined;
    try server.startTls();

    const client = try testConnect(server.port);
    const answer = testTlsExchange(client);
    client.close(std.testing.io);

    // This test checks memory only. The stop result has its own test.
    server.stop() catch |err| switch (err) {
        else => {},
    };

    try answer;
}

test "zix http2 grpc: async, busy TLS connections do not hold a new one" {
    if (comptime !posix_only) return error.SkipZigTest;

    var server: TestServer = undefined;
    try server.startTls();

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

test "zix http2 grpc: async, runTls returns cleanly on cancel" {
    if (comptime !posix_only) return error.SkipZigTest;

    var server: TestServer = undefined;
    try server.startTls();

    const client = try testConnect(server.port);
    const answer = testTlsExchange(client);
    client.close(std.testing.io);

    const stopped = server.stop();

    try answer;
    try stopped;
}

test "zix http2 grpc: async, runTls keeps accepting after running out of descriptors" {
    if (!isLinux()) return;

    var server: TestServer = undefined;
    try server.startTls();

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

test "zix http2 grpc: async, stop shuts down a TLS connection that stays open" {
    if (comptime !posix_only) return error.SkipZigTest;

    var server: TestServer = undefined;
    try server.startTls();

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

