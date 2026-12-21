//! ZIX Http1 connection
//!
//! ### file: src/zix/tcp/http1/connection.zig
//! 
//! ### author: Prana Ron
//! 
//! ---------------------------------------------------------
//! 
//! ### brief:
//! 
//! Accept-side entry: install worker state and hand the fd to serve.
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
const async_cache = @import("../../utils/cache/async.zig");
const cache = @import("cache.zig");
const handler = @import("handler.zig");
const compress = @import("compress.zig");
const head = @import("head.zig");
const header = @import("header.zig");
const serve = @import("serve.zig");
const static = @import("static.zig");
const CacheSize = @import("../../utils/cache/CacheSize.zig");
const ConnArgs = @import("ConnArgs.zig");
const ConnEntry = @import("ConnEntry.zig");
const Served = @import("served.zig").Served;

// --------------------------------------------------------- //
// Private:

/// Install this pool thread's response cache, or clear it when caching is off
/// or the cache could not be built.
///
/// Note:
/// - A held cache is kept from being freed until releaseCache() runs.
///
/// Param:
/// args - ConnArgs (cache knobs of this connection)
///
/// Return:
/// - bool (true when the connection holds the cache and must call releaseCache)
fn installCache(args: ConnArgs) bool {
    if (!args.cache_response) {
        cache.setCache(null, 0);

        return false;
    }

    const size: CacheSize = .{
        .max_entries = args.cache_max_entries,
        .max_value_bytes = args.cache_max_value_bytes,
    };

    if (async_cache.acquire(size)) |resp_cache| {
        cache.setCache(resp_cache, args.cache_ttl_ms);
    } else {
        cache.setCache(null, 0);
    }

    return true;
}

/// Clear this thread's cache pointer and end the connection's hold.
fn releaseCache() void {
    cache.setCache(null, 0);
    async_cache.release();
}

// --------------------------------------------------------- //
// Public:

/// The wall-clock deadline for a connection accepted now.
pub fn connDeadline(io: std.Io, timeout_ms: u32) std.Io.Clock.Timestamp {
    return std.Io.Clock.Timestamp.fromNow(
        io,
        std.Io.Clock.Duration{
            .raw = std.Io.Duration.fromMilliseconds(timeout_ms), .clock = .real 
        },
    );
}

/// Install the per-thread request knobs and this thread's response cache.
/// Call once on each worker thread, and pair it with endWorker.
///
/// Param:
/// args - ConnArgs (the server knobs)
///
/// Return:
/// - bool (pass it to endWorker)
pub fn beginWorker(args: ConnArgs) bool {
    head.setDateHeader(args.send_date_header);
    static.setStatic(args.public_dir, args.io);
    header.setMaxResponseHeaders(args.max_response_headers);
    handler.setAccessLogger(args.logger);
    compress.setCompression(args.compress, args.compression_min_size, args.compression_max_out);

    return installCache(args);
}

/// End this thread's hold on its response cache.
///
/// Param:
/// cache_held - bool (what beginWorker returned)
///
/// Return:
/// - void
pub fn endWorker(cache_held: bool) void {
    if (cache_held) releaseCache();
}

/// Serve one readable connection on a thread that ran beginWorker.
///
/// Param:
/// args - ConnArgs (the server knobs)
/// entry - *ConnEntry (the connection, held by this thread alone)
///
/// Return:
/// - Served (park the connection again, or close it)
pub fn serveEntry(args: ConnArgs, entry: *ConnEntry) Served {
    const fresh = entry.fresh;
    entry.fresh = false;

    return serve.serveReady(
        entry.fd,
        args.handler,
        .{
            .nodelay = fresh,
            .handler_timeout_ms = args.handler_timeout_ms,
            .large_body_recv_buf = args.large_body_recv_buf,
            .max_recv_buf = args.max_recv_buf,
            .max_request_body = args.max_request_body,
            .ws_recv_buf = args.ws_recv_buf,
        },
        args.io,
    );
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const ServeOpts = @import("ServeOpts.zig");
const pair = @import("../../utils/socket/pair.zig");

fn probeHandler(
    _: *@import("Request.zig"),
    _: *@import("Response.zig"),
    _: *@import("Context.zig"),
) anyerror!void {}

fn testArgs(cache_on: bool) ConnArgs {
    return .{
        .io = std.testing.io,
        .handler = probeHandler,
        .cache_response = cache_on,
        .cache_ttl_ms = 2500,
        .cache_max_entries = 8,
        .cache_max_value_bytes = 1024,
    };
}

/// Runs installCache on its own thread, so the threadlocal cache slots die
/// with that thread instead of leaking into later tests.
const InstallProbe = struct {
    installed: bool = false,
    ttl_ms: u32 = 0,

    fn run(self: *InstallProbe, cache_on: bool) void {
        const cache_held = installCache(testArgs(cache_on));

        self.installed = cache.tl_cache != null;
        self.ttl_ms = cache.cacheTtl();

        if (cache_held) releaseCache();
    }
};

/// Slow-path count of cachedHandler. A cache hit returns before it counts.
var cached_miss_count: usize = 0;

/// Exact wire bytes cachedHandler answers with, on a miss and on a hit.
const CACHED_RESPONSE =
    "HTTP/1.1 200 Ok\r\nContent-Type: text/plain\r\n" ++
    "Content-Length: 6\r\n\r\ncached";

fn cachedHandler(
    req: *@import("Request.zig"),
    res: *@import("Response.zig"),
    _: *@import("Context.zig"),
) anyerror!void {
    if (try res.sendFromCache(req)) return;

    cached_miss_count += 1;
    res.setContentType(.TEXT_PLAIN);

    try res.sendCached(req, "cached", 60_000);
}

/// Serves one connection the way a .ASYNC worker does:
/// install the thread cache, then hand the fd to serve. Runs on its own
/// thread so the threadlocal slots die with it.
const ServeProbe = struct {
    fn run(fd: std.posix.fd_t) void {
        head.setDateHeader(false);

        const cache_held = installCache(testArgs(true));
        defer if (cache_held) releaseCache();

        serve.serveConn(
            fd,
            cachedHandler,
            .{
                .max_recv_buf = ServeOpts.BUF_SIZE,
            },
            std.testing.io,
        );
    }
};

const compression = @import("../../utils/compression/compression.zig");

/// Body sendNegotiated compresses in the compression parity test.
const NEGOTIATED_BODY = blk: {
    const unit = "zix compression parity body. ";
    var text: [unit.len * 40]u8 = undefined;
    for (0..40) |i| @memcpy(text[i * unit.len ..][0..unit.len], unit);

    break :blk text;
};

fn negotiatedHandler(
    req: *@import("Request.zig"),
    res: *@import("Response.zig"),
    _: *@import("Context.zig"),
) anyerror!void {
    res.setContentType(.TEXT_PLAIN);

    try res.sendNegotiated(req, &NEGOTIATED_BODY);
}

/// Serves one connection with the compression policy installed the way
/// a .ASYNC worker does. Runs on its own thread so the
/// threadlocal policy dies with it.
const CompressProbe = struct {
    fn run(fd: std.posix.fd_t) void {
        head.setDateHeader(false);

        var args = testArgs(false);
        args.compress = true;
        compress.setCompression(
            args.compress,
            args.compression_min_size,
            args.compression_max_out,
        );

        serve.serveConn(
            fd,
            negotiatedHandler,
            .{
                .max_recv_buf = ServeOpts.BUF_SIZE,
            },
            std.testing.io,
        );
    }
};

test "zix http1: connection, deadline is in the future" {
    const io = std.testing.io;
    const now = std.Io.Clock.Timestamp.now(io, .real);
    const deadline = connDeadline(io, 1000);

    try std.testing.expect(deadline.compare(.gt, now));
}

test "zix http1: connection, zero timeout deadline is now" {
    const io = std.testing.io;
    const now = std.Io.Clock.Timestamp.now(io, .real);
    const deadline = connDeadline(io, 0);

    try std.testing.expect(deadline.compare(.gte, now));
}

test "zix http1: connection, installCache sets the thread cache when on" {
    var probe: InstallProbe = .{};

    const thread = try std.Thread.spawn(.{}, InstallProbe.run, .{ &probe, true });
    thread.join();

    try std.testing.expect(probe.installed);
    try std.testing.expectEqual(@as(u32, 2500), probe.ttl_ms);
    try std.testing.expectEqual(@as(usize, 1), async_cache.reclaim());
}

test "zix http1: connection, installCache clears the thread cache when off" {
    var probe: InstallProbe = .{};

    const thread = try std.Thread.spawn(.{}, InstallProbe.run, .{ &probe, false });
    thread.join();

    try std.testing.expect(!probe.installed);
    try std.testing.expectEqual(@as(usize, 0), async_cache.reclaim());
}

test "zix http1: connection, serves a miss then a hit from the response cache" {
    var fds: [2]std.posix.fd_t = undefined;
    try pair.open(std.testing.io, &fds);
    defer _ = std.posix.system.close(fds[0]);

    cached_miss_count = 0;

    const request =
        "GET /cached HTTP/1.1\r\nConnection: keep-alive\r\n\r\n" ++
        "GET /cached HTTP/1.1\r\nConnection: close\r\n\r\n";
    const written = std.posix.system.write(fds[0], request.ptr, request.len);

    try std.testing.expectEqual(std.posix.E.SUCCESS, std.posix.errno(written));
    try std.testing.expectEqual(@as(usize, request.len), @as(usize, @intCast(written)));

    const thread = try std.Thread.spawn(.{}, ServeProbe.run, .{fds[1]});
    thread.join();
    _ = std.posix.system.close(fds[1]);

    var out: [1024]u8 = undefined;
    var len: usize = 0;
    while (len < out.len) {
        const count = try std.posix.read(fds[0], out[len..]);
        if (count == 0) break;

        len += count;
    }

    try std.testing.expectEqual(@as(usize, 1), async_cache.reclaim());
    try std.testing.expectEqual(@as(usize, 1), cached_miss_count);
    try std.testing.expectEqual(CACHED_RESPONSE.len * 2, len);
    try std.testing.expectEqualStrings(CACHED_RESPONSE, out[0..CACHED_RESPONSE.len]);
    try std.testing.expectEqualStrings(CACHED_RESPONSE, out[CACHED_RESPONSE.len..len]);
}

test "zix http1: connection, serves gzip through sendNegotiated" {
    var fds: [2]std.posix.fd_t = undefined;
    try pair.open(std.testing.io, &fds);
    defer _ = std.posix.system.close(fds[0]);

    const request = "GET /gz HTTP/1.1\r\nAccept-Encoding: gzip\r\nConnection: close\r\n\r\n";
    const written = std.posix.system.write(fds[0], request.ptr, request.len);

    try std.testing.expectEqual(std.posix.E.SUCCESS, std.posix.errno(written));
    try std.testing.expectEqual(@as(usize, request.len), @as(usize, @intCast(written)));

    const thread = try std.Thread.spawn(.{}, CompressProbe.run, .{fds[1]});
    thread.join();
    _ = std.posix.system.close(fds[1]);

    var out: [4096]u8 = undefined;
    var len: usize = 0;
    while (len < out.len) {
        const count = try std.posix.read(fds[0], out[len..]);
        if (count == 0) break;

        len += count;
    }

    const response = out[0..len];
    try std.testing.expect(std.mem.indexOf(u8, response, "Content-Encoding: gzip\r\n") != null);

    const head_end = std.mem.indexOf(u8, response, "\r\n\r\n").?;
    const plain = try compression.decode(
        std.testing.allocator,
        .GZIP,
        response[head_end + 4 ..],
        1 << 16,
    );
    defer std.testing.allocator.free(plain);

    try std.testing.expectEqualStrings(&NEGOTIATED_BODY, plain);
}

test "zix http1: connection, serveEntry parks and is no longer fresh" {
    var fds: [2]std.posix.fd_t = undefined;
    try pair.open(std.testing.io, &fds);
    defer _ = std.posix.system.close(fds[0]);
    defer _ = std.posix.system.close(fds[1]);

    const request = "GET / HTTP/1.1\r\nHost: zix\r\n\r\n";
    const rc = std.posix.system.write(fds[0], request, request.len);
    try std.testing.expectEqual(std.posix.E.SUCCESS, std.posix.errno(rc));

    var entry: ConnEntry = .{
        .fd = fds[1],
    };

    try std.testing.expectEqual(Served.PARK, serveEntry(testArgs(false), &entry));
    try std.testing.expect(!entry.fresh);
}

