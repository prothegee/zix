//! ZIX Http3 static
//!
//! ### file: src/zix/udp/http3/static.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The public_dir fallback for unmatched routes. The body comes from the static
//! cache as resident bytes, and its pin is held until the engine has sent it.
//!
//! ### note:
//!
//! An HTTP/3 body outlives the handler: a large one is read again for every
//! packet and every retransmission. So it must come from the cache, the pin
//! travels out on Context.static_slot, and serving needs
//! public_dir_cache_ttl_ms above 0.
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
const Request = @import("Request.zig");
const Response = @import("Response.zig");
const Context = @import("Context.zig");
const ContentEncoding = @import("content_encoding.zig").ContentEncoding;
const Encoding = @import("../../utils/http/encoding.zig").Encoding;
const StaticCacheRegistry = @import("../../utils/static/StaticCacheRegistry.zig");

// --------------------------------------------------------- //
// Private:

/// Coarse monotonic clock for the cache TTL.
fn nowMillis(io: std.Io) u64 {
    return @intCast(std.Io.Clock.Timestamp.now(io, .awake).raw.toMilliseconds());
}

/// The coding this engine emits for a cache variant. Deflate has no sibling
/// file and no QPACK static entry, so it maps to identity.
fn contentEncodingFor(encoding: Encoding) ContentEncoding {
    return switch (encoding) {
        .IDENTITY, .DEFLATE => .identity,
        .GZIP => .gzip,
        .BR => .br,
    };
}

// --------------------------------------------------------- //
// Public:

/// Serve a file from ctx.public_dir as the whole response body.
///
/// Note:
/// - The body comes from the static cache as resident bytes and the pin stays
///   held on ctx.static_slot: the engine reads the body again for every packet
///   and every retransmission. Only the engine releases it, through releasePin.
/// - Needs public_dir_cache_ttl_ms above 0. With the cache off there is no body
///   that outlives the handler, so the caller answers 404.
/// - ".." is rejected. Range (RFC 7233) is not served.
///
/// Param:
/// req - *const Request (read for accept-encoding)
/// res - *Response (body, content type, and coding are set here)
/// ctx - *Context (io, public_dir, and the static_slot handed back)
/// req_path - []const u8 (request path without the leading slash)
///
/// Return:
/// - bool (false when the file is missing, the path is unsafe, or the cache is
///   off, the caller sends 404)
pub fn serve(req: *const Request, res: *Response, ctx: *Context, req_path: []const u8) bool {
    const cache = StaticCacheRegistry.shared.instance() orelse return false;
    const accept: ?[]const u8 = if (req.accept_encoding.len > 0) req.accept_encoding else null;
    const hit = cache.acquireMapped(
        ctx.io,
        ctx.public_dir,
        req_path,
        accept,
        StaticCacheRegistry.shared.ttl_ms,
        nowMillis(ctx.io),
    ) orelse return false;
    const bytes = hit.bytes orelse {
        cache.release(hit);

        return false;
    };

    res.content_type = hit.content_type;
    res.setContentEncoding(contentEncodingFor(hit.encoding));
    res.send(bytes);
    ctx.static_slot = hit.slot;

    return true;
}

/// The router fallback: serve `path` from ctx.public_dir.
///
/// Param:
/// req - *const Request (read for accept-encoding)
/// res - *Response (filled on a hit)
/// ctx - *Context (empty public_dir turns the fallback off)
/// path - []const u8 (request path without the query string)
///
/// Return:
/// - bool (true when the response was filled)
pub fn fallback(req: *const Request, res: *Response, ctx: *Context, path: []const u8) bool {
    if (ctx.public_dir.len == 0) return false;

    const stripped = if (path.len > 0 and path[0] == '/') path[1..] else path;
    if (stripped.len == 0) return false;

    return serve(req, res, ctx, stripped);
}

/// Release a pin serve handed out, once the engine has sent those bytes.
///
/// Note:
/// - Null and a shut-down cache are no-ops.
/// - Releasing early lets the entry be reclaimed while the pump still reads it.
///
/// Param:
/// slot - ?u32 (Context.static_slot of the response)
///
/// Return:
/// - void
pub fn releasePin(slot: ?u32) void {
    const pinned = slot orelse return;
    const cache = StaticCacheRegistry.shared.instance() orelse return;

    cache.releaseSlot(pinned);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testContext(public_dir: []const u8) Context {
    return .{
        .stream_id = 0,
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        .public_dir = public_dir,
    };
}

fn testRequest(path: []const u8, accept_encoding: []const u8) Request {
    return .{
        .method = "GET",
        .path = path,
        .accept_encoding = accept_encoding,
    };
}

fn writeFixture(tmp: *std.testing.TmpDir, name: []const u8, data: []const u8) void {
    tmp.dir.writeFile(std.testing.io, .{
        .sub_path = name,
        .data = data,
    }) catch |err| switch (err) {
        else => @panic("fixture write failed"),
    };
}

const SNAPSHOT_MAX_BYTES = @import("../../utils/static/StaticVariant.zig").SNAPSHOT_MAX_BYTES;

/// Write a file of `len` bytes, every byte `fill`.
fn writeSizedFixture(tmp: *std.testing.TmpDir, name: []const u8, len: usize, fill: u8) !void {
    const data = try std.testing.allocator.alloc(u8, len);
    defer std.testing.allocator.free(data);
    @memset(data, fill);

    writeFixture(tmp, name, data);
}

fn fixtureRoot(tmp: *std.testing.TmpDir, buf: []u8) []const u8 {
    const root = std.fmt.bufPrint(buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});

    return root catch |err| switch (err) {
        error.NoSpaceLeft => @panic("fixture path too long"),
    };
}

test "zix http3: static, contentEncodingFor maps only what the wire can carry" {
    try std.testing.expectEqual(ContentEncoding.identity, contentEncodingFor(.IDENTITY));
    try std.testing.expectEqual(ContentEncoding.gzip, contentEncodingFor(.GZIP));
    try std.testing.expectEqual(ContentEncoding.br, contentEncodingFor(.BR));
    try std.testing.expectEqual(ContentEncoding.identity, contentEncodingFor(.DEFLATE));
}

test "zix http3: static, serve declines without a cache" {
    try std.testing.expect(StaticCacheRegistry.shared.instance() == null);

    var res: Response = .{};
    var ctx = testContext("./public");
    const req = testRequest("/anything.txt", "");

    try std.testing.expect(!serve(&req, &res, &ctx, "anything.txt"));
    try std.testing.expect(!res.sent);
    try std.testing.expect(ctx.static_slot == null);
}

test "zix http3: static, serve fills the response and keeps the pin" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    writeFixture(&tmp, "page.html", "<h1>h3 static</h1>");

    _ = try StaticCacheRegistry.shared.install(16, 60_000);
    defer StaticCacheRegistry.shared.shutdown(std.testing.io);

    var root_buf: [64]u8 = undefined;
    var res: Response = .{};
    var ctx = testContext(fixtureRoot(&tmp, &root_buf));
    const req = testRequest("/page.html", "");

    try std.testing.expect(serve(&req, &res, &ctx, "page.html"));
    try std.testing.expect(res.sent);
    try std.testing.expectEqualStrings("<h1>h3 static</h1>", res.body);
    try std.testing.expectEqualStrings("text/html", res.content_type);
    try std.testing.expectEqual(ContentEncoding.identity, res.content_encoding);
    try std.testing.expect(ctx.static_slot != null);

    releasePin(ctx.static_slot);
}

test "zix http3: static, the body outlives the handler frame" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var payload: [8192]u8 = undefined;
    for (&payload, 0..) |*byte, index| byte.* = @intCast('a' + index % 26);
    writeFixture(&tmp, "big.bin", &payload);

    _ = try StaticCacheRegistry.shared.install(16, 60_000);
    defer StaticCacheRegistry.shared.shutdown(std.testing.io);

    var root_buf: [64]u8 = undefined;
    const root = fixtureRoot(&tmp, &root_buf);
    var res: Response = .{};
    var slot: ?u32 = null;
    {
        var ctx = testContext(root);
        const req = testRequest("/big.bin", "");

        try std.testing.expect(serve(&req, &res, &ctx, "big.bin"));
        slot = ctx.static_slot;
    }

    try std.testing.expectEqualSlices(u8, &payload, res.body);

    releasePin(slot);
}

test "zix http3: static, serve picks a precompressed sibling" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    writeFixture(&tmp, "app.js", "the plain bundle");
    writeFixture(&tmp, "app.js.br", "squeezed");

    _ = try StaticCacheRegistry.shared.install(16, 60_000);
    defer StaticCacheRegistry.shared.shutdown(std.testing.io);

    var root_buf: [64]u8 = undefined;
    var res: Response = .{};
    var ctx = testContext(fixtureRoot(&tmp, &root_buf));
    const req = testRequest("/app.js", "br, gzip");

    try std.testing.expect(serve(&req, &res, &ctx, "app.js"));
    try std.testing.expectEqualStrings("squeezed", res.body);
    try std.testing.expectEqual(ContentEncoding.br, res.content_encoding);
    try std.testing.expectEqualStrings("application/javascript", res.content_type);

    releasePin(ctx.static_slot);
}

test "zix http3: static, serve rejects traversal" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    _ = try StaticCacheRegistry.shared.install(16, 60_000);
    defer StaticCacheRegistry.shared.shutdown(std.testing.io);

    var root_buf: [64]u8 = undefined;
    var res: Response = .{};
    var ctx = testContext(fixtureRoot(&tmp, &root_buf));
    const req = testRequest("/x", "");

    try std.testing.expect(!serve(&req, &res, &ctx, "../etc/passwd"));
    try std.testing.expect(!res.sent);
    try std.testing.expect(ctx.static_slot == null);
}

test "zix http3: static, serve declines a missing file" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    _ = try StaticCacheRegistry.shared.install(16, 60_000);
    defer StaticCacheRegistry.shared.shutdown(std.testing.io);

    var root_buf: [64]u8 = undefined;
    var res: Response = .{};
    var ctx = testContext(fixtureRoot(&tmp, &root_buf));
    const req = testRequest("/absent.txt", "");

    try std.testing.expect(!serve(&req, &res, &ctx, "absent.txt"));
    try std.testing.expect(ctx.static_slot == null);
}

test "zix http3: static, serve holds one pin and releasePin returns it" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    writeFixture(&tmp, "counted.txt", "pin accounting");

    _ = try StaticCacheRegistry.shared.install(16, 60_000);
    defer StaticCacheRegistry.shared.shutdown(std.testing.io);

    const cache = StaticCacheRegistry.shared.instance().?;
    var root_buf: [64]u8 = undefined;
    var res: Response = .{};
    var ctx = testContext(fixtureRoot(&tmp, &root_buf));
    const req = testRequest("/counted.txt", "");

    try std.testing.expect(serve(&req, &res, &ctx, "counted.txt"));
    const slot = ctx.static_slot.?;
    try std.testing.expectEqual(@as(u32, 1), cache.pinCount(slot));

    releasePin(ctx.static_slot);
    try std.testing.expectEqual(@as(u32, 0), cache.pinCount(slot));
}

test "zix http3: static, a released pin lets the entry be re-resolved" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    writeFixture(&tmp, "stale.txt", "first");

    _ = try StaticCacheRegistry.shared.install(16, 60_000);
    defer StaticCacheRegistry.shared.shutdown(std.testing.io);

    const cache = StaticCacheRegistry.shared.instance().?;
    var root_buf: [64]u8 = undefined;
    const root = fixtureRoot(&tmp, &root_buf);
    var res: Response = .{};
    var ctx = testContext(root);
    const req = testRequest("/stale.txt", "");

    try std.testing.expect(serve(&req, &res, &ctx, "stale.txt"));
    releasePin(ctx.static_slot);

    writeFixture(&tmp, "stale.txt", "second-and-longer");
    const past_window = nowMillis(std.testing.io) + 10_000;
    const refreshed = cache.acquireMapped(
        std.testing.io,
        root,
        "stale.txt",
        null,
        1000,
        past_window,
    ).?;
    defer cache.release(refreshed);

    try std.testing.expectEqualStrings("second-and-longer", refreshed.bytes.?);
}

test "zix http3: static, an in-flight body survives an in-place rewrite" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    writeFixture(&tmp, "inflight.txt", "still sending");

    _ = try StaticCacheRegistry.shared.install(16, 60_000);
    defer StaticCacheRegistry.shared.shutdown(std.testing.io);

    var root_buf: [64]u8 = undefined;
    var res: Response = .{};
    var ctx = testContext(fixtureRoot(&tmp, &root_buf));
    const req = testRequest("/inflight.txt", "");

    try std.testing.expect(serve(&req, &res, &ctx, "inflight.txt"));
    const held = res.body;
    writeFixture(&tmp, "inflight.txt", "replaced on disk");

    try std.testing.expectEqualStrings("still sending", held);

    releasePin(ctx.static_slot);
}

test "zix http3: static, fallback without public_dir declines" {
    var res: Response = .{};
    var ctx = testContext("");
    const req = testRequest("/page.html", "");

    try std.testing.expect(!fallback(&req, &res, &ctx, "/page.html"));
    try std.testing.expect(!res.sent);
}

test "zix http3: static, fallback on the root path declines" {
    var res: Response = .{};
    var ctx = testContext("./public");
    const req = testRequest("/", "");

    try std.testing.expect(!fallback(&req, &res, &ctx, "/"));
    try std.testing.expect(!fallback(&req, &res, &ctx, ""));
}

test "zix http3: static, fallback strips the leading slash" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    writeFixture(&tmp, "page.html", "<p>fallback</p>");

    _ = try StaticCacheRegistry.shared.install(16, 60_000);
    defer StaticCacheRegistry.shared.shutdown(std.testing.io);

    var root_buf: [64]u8 = undefined;
    var res: Response = .{};
    var ctx = testContext(fixtureRoot(&tmp, &root_buf));
    const req = testRequest("/page.html", "");

    try std.testing.expect(fallback(&req, &res, &ctx, "/page.html"));
    try std.testing.expectEqualStrings("<p>fallback</p>", res.body);

    releasePin(ctx.static_slot);
}

test "zix http3: static, releasePin tolerates null and no cache" {
    releasePin(null);

    try std.testing.expect(StaticCacheRegistry.shared.instance() == null);
    releasePin(0);
}

test "zix http3: static, serve declines a file past SNAPSHOT_MAX_BYTES" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeSizedFixture(&tmp, "huge.bin", @intCast(SNAPSHOT_MAX_BYTES + 1), 'z');

    _ = try StaticCacheRegistry.shared.install(16, 60_000);
    defer StaticCacheRegistry.shared.shutdown(std.testing.io);

    var root_buf: [64]u8 = undefined;
    var res: Response = .{};
    var ctx = testContext(fixtureRoot(&tmp, &root_buf));
    const req = testRequest("/huge.bin", "");

    try std.testing.expect(!serve(&req, &res, &ctx, "huge.bin"));
    try std.testing.expect(ctx.static_slot == null);
}

test "zix http3: static, serve sends a file at SNAPSHOT_MAX_BYTES" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const at_limit: usize = @intCast(SNAPSHOT_MAX_BYTES);
    try writeSizedFixture(&tmp, "limit.bin", at_limit, 'q');

    _ = try StaticCacheRegistry.shared.install(16, 60_000);
    defer StaticCacheRegistry.shared.shutdown(std.testing.io);

    var root_buf: [64]u8 = undefined;
    var res: Response = .{};
    var ctx = testContext(fixtureRoot(&tmp, &root_buf));
    const req = testRequest("/limit.bin", "");

    try std.testing.expect(serve(&req, &res, &ctx, "limit.bin"));
    try std.testing.expectEqual(at_limit, res.body.len);
    try std.testing.expectEqual(@as(u8, 'q'), res.body[at_limit - 1]);

    releasePin(ctx.static_slot);
}

test "zix http3: static, serve sends a zero-byte file as an empty body" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    writeFixture(&tmp, "empty.txt", "");

    _ = try StaticCacheRegistry.shared.install(16, 60_000);
    defer StaticCacheRegistry.shared.shutdown(std.testing.io);

    var root_buf: [64]u8 = undefined;
    var res: Response = .{};
    var ctx = testContext(fixtureRoot(&tmp, &root_buf));
    const req = testRequest("/empty.txt", "");

    try std.testing.expect(serve(&req, &res, &ctx, "empty.txt"));
    try std.testing.expect(res.sent);
    try std.testing.expectEqual(@as(usize, 0), res.body.len);

    releasePin(ctx.static_slot);
}

test "zix http3: static, an in-flight body survives a truncation" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const original_len: usize = 64 * 1024;
    try writeSizedFixture(&tmp, "shrink.bin", original_len, 'a');

    _ = try StaticCacheRegistry.shared.install(16, 60_000);
    defer StaticCacheRegistry.shared.shutdown(std.testing.io);

    var root_buf: [64]u8 = undefined;
    var res: Response = .{};
    var ctx = testContext(fixtureRoot(&tmp, &root_buf));
    const req = testRequest("/shrink.bin", "");

    try std.testing.expect(serve(&req, &res, &ctx, "shrink.bin"));
    writeFixture(&tmp, "shrink.bin", "tiny");

    try std.testing.expectEqual(original_len, res.body.len);
    try std.testing.expectEqual(@as(u8, 'a'), res.body[original_len - 1]);

    releasePin(ctx.static_slot);
}

test "zix http3: static, serve declines an absolute or empty path" {
    _ = try StaticCacheRegistry.shared.install(16, 60_000);
    defer StaticCacheRegistry.shared.shutdown(std.testing.io);

    var res: Response = .{};
    var ctx = testContext("public");
    const req = testRequest("/x", "");

    try std.testing.expect(!serve(&req, &res, &ctx, "/etc/passwd"));
    try std.testing.expect(!serve(&req, &res, &ctx, ""));
    try std.testing.expect(ctx.static_slot == null);
}

test "zix http3: static, two responses share one snapshot and pin it twice" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    writeFixture(&tmp, "shared.txt", "one snapshot");

    _ = try StaticCacheRegistry.shared.install(16, 60_000);
    defer StaticCacheRegistry.shared.shutdown(std.testing.io);

    const cache = StaticCacheRegistry.shared.instance().?;
    var root_buf: [64]u8 = undefined;
    const root = fixtureRoot(&tmp, &root_buf);
    const req = testRequest("/shared.txt", "");
    var first_res: Response = .{};
    var first_ctx = testContext(root);
    var second_res: Response = .{};
    var second_ctx = testContext(root);

    try std.testing.expect(serve(&req, &first_res, &first_ctx, "shared.txt"));
    try std.testing.expect(serve(&req, &second_res, &second_ctx, "shared.txt"));
    try std.testing.expectEqual(first_res.body.ptr, second_res.body.ptr);
    try std.testing.expectEqual(@as(u32, 2), cache.pinCount(first_ctx.static_slot.?));

    releasePin(first_ctx.static_slot);
    try std.testing.expectEqual(@as(u32, 1), cache.pinCount(second_ctx.static_slot.?));

    releasePin(second_ctx.static_slot);
}

