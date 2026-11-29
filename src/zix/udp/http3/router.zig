//! ZIX Http3 router
//!
//! ### file: src/zix/udp/http3/router.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Comptime router for the HTTP/3 handler shape: EXACT, PARAM, and PREFIX
//! matching over the path before its query string, then the static fallback and
//! 404.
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
const HandlerFn = @import("handler.zig").HandlerFn;
const Request = @import("Request.zig");
const Response = @import("Response.zig");
const Context = @import("Context.zig");
const PathParam = @import("PathParam.zig");
const static = @import("static.zig");

// --------------------------------------------------------- //
// Private:

/// The params captured by the PARAM route that matched this request. It points
/// into the matched router's own store. Thread-local because a worker serves
/// one request at a time. Values borrow the request path for the call.
threadlocal var tl_params: []const PathParam = &.{};

/// Count the `:params` in one route pattern.
fn countParams(pattern: []const u8) usize {
    var count: usize = 0;
    var segments = std.mem.splitScalar(u8, pattern, '/');
    while (segments.next()) |segment| {
        if (std.mem.startsWith(u8, segment, ":")) count += 1;
    }

    return count;
}

/// Match a parameterized pattern against a path, writing params into store.
///
/// Note:
/// - A failed match may leave partial writes in store. The caller publishes
///   store only on success.
///
/// Return:
/// - ?usize (params written, null on no match or more params than store)
fn matchParam(pattern: []const u8, path: []const u8, store: []PathParam) ?usize {
    var pat_it = std.mem.splitScalar(u8, pattern, '/');
    var path_it = std.mem.splitScalar(u8, path, '/');
    var count: usize = 0;

    while (true) {
        const pat_seg = pat_it.next();
        const path_seg = path_it.next();
        if (pat_seg == null and path_seg == null) break;
        if (pat_seg == null or path_seg == null) return null;

        const pat_token = pat_seg.?;
        const path_token = path_seg.?;
        if (std.mem.startsWith(u8, pat_token, ":")) {
            if (path_token.len == 0) return null;
            if (count >= store.len) return null;

            store[count] = .{
                .name = pat_token[1..],
                .value = path_token,
            };
            count += 1;
        } else {
            if (!std.mem.eql(u8, pat_token, path_token)) return null;
        }
    }

    return count;
}

// --------------------------------------------------------- //
// Public:

pub const RouteKind = enum(u8) {
    EXACT,
    PREFIX,
    PARAM,
};

pub const Route = struct {
    path: []const u8,
    handler: HandlerFn,
    kind: RouteKind = .EXACT,
};

/// Build a router type whose dispatch table is fixed at compile time.
///
/// Note:
/// - EXACT routes go into a StaticStringMap, PARAM and PREFIX routes into
///   comptime arrays walked with inline for.
/// - Priority: EXACT > PARAM (first registered wins) > PREFIX (longest wins),
///   then the public_dir file, then 404.
/// - Matching uses the path before the query string.
/// - The param store is sized to the PARAM route with the most params.
///
/// Usage:
/// ```zig
/// const Routes = zix.Http3.Router(&[_]zix.Http3.Route{
///     .{
///         .path = "/",
///         .handler = homeHandler,
///     },
///     .{
///         .path = "/users/:id",
///         .handler = userHandler,
///         .kind = .PARAM,
///     },
/// });
///
/// var server = zix.Http3.Server.init(Routes.dispatch, config);
/// ```
///
/// Param:
/// routes - []const Route (comptime-known route table)
///
/// Return:
/// - type
pub fn Router(comptime routes: []const Route) type {
    const exact_count = blk: {
        var n: usize = 0;
        for (routes) |route| if (route.kind == .EXACT) {
            n += 1;
        };
        break :blk n;
    };
    const prefix_count = blk: {
        var n: usize = 0;
        for (routes) |route| if (route.kind == .PREFIX) {
            n += 1;
        };
        break :blk n;
    };
    const param_count = blk: {
        var n: usize = 0;
        for (routes) |route| if (route.kind == .PARAM) {
            n += 1;
        };
        break :blk n;
    };
    const max_params = blk: {
        var n: usize = 0;
        for (routes) |route| if (route.kind == .PARAM) {
            n = @max(n, countParams(route.path));
        };
        break :blk n;
    };

    const exact_pairs: [exact_count]struct { []const u8, HandlerFn } = blk: {
        var arr: [exact_count]struct { []const u8, HandlerFn } = undefined;
        var i: usize = 0;
        for (routes) |route| {
            if (route.kind == .EXACT) {
                arr[i] = .{ route.path, route.handler };
                i += 1;
            }
        }
        break :blk arr;
    };

    const prefix_routes: [prefix_count]Route = blk: {
        var arr: [prefix_count]Route = undefined;
        var i: usize = 0;
        for (routes) |route| {
            if (route.kind == .PREFIX) {
                arr[i] = route;
                i += 1;
            }
        }
        break :blk arr;
    };

    const param_routes: [param_count]Route = blk: {
        var arr: [param_count]Route = undefined;
        var i: usize = 0;
        for (routes) |route| {
            if (route.kind == .PARAM) {
                arr[i] = route;
                i += 1;
            }
        }
        break :blk arr;
    };

    const exact_map = std.StaticStringMap(HandlerFn).initComptime(exact_pairs);

    return struct {
        /// This router's param slots, one per param of its largest PARAM route.
        threadlocal var params: [max_params]PathParam = undefined;

        /// Dispatch the request to the best matching route. Usable as a HandlerFn.
        ///
        /// Note:
        /// - Unknown paths get 404 "Not Found".
        pub fn dispatch(req: *const Request, res: *Response, ctx: *Context) anyerror!void {
            tl_params = &.{};

            const query_at = std.mem.indexOfScalar(u8, req.path, '?');
            const path = if (query_at) |at| req.path[0..at] else req.path;

            // Pass 1: exact, O(1) hash lookup
            if (exact_map.get(path)) |handler| {
                return handler(req, res, ctx);
            }

            // Pass 2: parameterized (first match wins)
            inline for (param_routes) |route| {
                if (matchParam(route.path, path, &params)) |count| {
                    tl_params = params[0..count];

                    return route.handler(req, res, ctx);
                }
            }

            // Pass 3: prefix (longest match wins)
            var best_len: usize = 0;
            var best_handler: ?HandlerFn = null;
            inline for (prefix_routes) |route| {
                if (std.mem.startsWith(u8, path, route.path)) {
                    const at_boundary =
                        path.len == route.path.len or
                        path[route.path.len] == '/';
                    if (at_boundary and route.path.len > best_len) {
                        best_len = route.path.len;
                        best_handler = route.handler;
                    }
                }
            }

            if (best_handler) |handler| {
                return handler(req, res, ctx);
            }

            // Pass 4: a file under public_dir, when one is configured.
            if (static.fallback(req, res, ctx, path)) return;

            res.setStatus(404);
            res.send("Not Found");
        }
    };
}

/// Look up a path parameter captured by the matched PARAM route.
///
/// Note:
/// - Only valid inside a handler reached via a PARAM route. The slice borrows
///   the request path and dies with the call.
///
/// Param:
/// name - []const u8 (param name without the leading ":")
///
/// Return:
/// - ?[]const u8 (value slice, null if no such param)
pub fn pathParam(name: []const u8) ?[]const u8 {
    for (tl_params) |param| {
        if (std.mem.eql(u8, param.name, name)) return param.value;
    }

    return null;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const TEN_PARAM_PATTERN = "/a/:p1/:p2/:p3/:p4/:p5/:p6/:p7/:p8/:p9/:p10";

fn testHome(_: *const Request, res: *Response, _: *Context) anyerror!void {
    res.send("home");
}

fn testUser(_: *const Request, res: *Response, _: *Context) anyerror!void {
    res.send(pathParam("id") orelse "none");
}

fn testStatic(_: *const Request, res: *Response, _: *Context) anyerror!void {
    res.send("static");
}

fn testStaticJs(_: *const Request, res: *Response, _: *Context) anyerror!void {
    res.send("static-js");
}

fn testLastParam(_: *const Request, res: *Response, _: *Context) anyerror!void {
    res.send(pathParam("p10") orelse "none");
}

/// Echo the body, or answer 400 when only part of it arrived.
fn testUpload(req: *const Request, res: *Response, _: *Context) anyerror!void {
    if (!req.bodyComplete()) {
        res.setStatus(400);
        res.send("incomplete body");

        return;
    }

    res.send(req.body);
}

const StaticCacheRegistry = @import("../../utils/static/StaticCacheRegistry.zig");

fn testWriteFixture(tmp: *std.testing.TmpDir, name: []const u8, data: []const u8) !void {
    try tmp.dir.writeFile(std.testing.io, .{
        .sub_path = name,
        .data = data,
    });
}

fn testFixtureRoot(tmp: *std.testing.TmpDir, buf: []u8) ![]const u8 {
    return std.fmt.bufPrint(buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});
}

/// Dispatch GET `path` through TestRoutes with `ctx`, the trio the engine builds.
fn testDispatchIn(path: []const u8, res: *Response, ctx: *Context) !void {
    const req: Request = .{
        .method = "GET",
        .path = path,
    };

    try TestRoutes.dispatch(&req, res, ctx);
}

fn testStaticContext(public_dir: []const u8) Context {
    return .{
        .stream_id = 0,
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        .public_dir = public_dir,
    };
}

fn storeLen(comptime RouterType: type) usize {
    return @typeInfo(@TypeOf(RouterType.params)).array.len;
}

/// Dispatch one request path through RouterType and return the response.
fn testDispatch(comptime RouterType: type, path: []const u8) !Response {
    const req: Request = .{
        .method = "GET",
        .path = path,
    };
    var res: Response = .{};
    var ctx: Context = .{
        .stream_id = 0,
        .io = std.testing.io,
        .allocator = std.testing.allocator,
    };
    try RouterType.dispatch(&req, &res, &ctx);

    return res;
}

const TestRoutes = Router(&[_]Route{
    .{
        .path = "/",
        .handler = testHome,
    },
    .{
        .path = "/users/:id",
        .handler = testUser,
        .kind = .PARAM,
    },
    .{
        .path = "/static",
        .handler = testStatic,
        .kind = .PREFIX,
    },
    .{
        .path = "/static/js",
        .handler = testStaticJs,
        .kind = .PREFIX,
    },
    .{
        .path = "/upload",
        .handler = testUpload,
    },
});

test "zix http3: router, matchParam captures a parameter" {
    var store: [1]PathParam = undefined;

    const count = matchParam("/users/:id", "/users/alice", &store);

    try std.testing.expectEqual(@as(?usize, 1), count);
    try std.testing.expectEqualStrings("id", store[0].name);
    try std.testing.expectEqualStrings("alice", store[0].value);
}

test "zix http3: router, matchParam captures two parameters" {
    var store: [2]PathParam = undefined;
    const count = matchParam("/org/:org/user/:id", "/org/zix/user/7", &store);

    try std.testing.expectEqual(@as(?usize, 2), count);
    try std.testing.expectEqualStrings("7", store[1].value);
}

test "zix http3: router, matchParam rejects too few segments" {
    var store: [1]PathParam = undefined;

    try std.testing.expect(matchParam("/users/:id", "/users", &store) == null);
}

test "zix http3: router, matchParam rejects too many segments" {
    var store: [1]PathParam = undefined;

    try std.testing.expect(matchParam("/users/:id", "/users/alice/posts", &store) == null);
}

test "zix http3: router, matchParam rejects an empty param value" {
    var store: [1]PathParam = undefined;

    try std.testing.expect(matchParam("/users/:id", "/users/", &store) == null);
}

test "zix http3: router, matchParam stops past the store" {
    var store: [1]PathParam = undefined;

    try std.testing.expect(matchParam("/a/:x/:y", "/a/1/2", &store) == null);
}

test "zix http3: router, countParams counts each param segment" {
    try std.testing.expectEqual(@as(usize, 2), countParams("/org/:org/user/:id"));
    try std.testing.expectEqual(@as(usize, 0), countParams("/a/b:c"));
}

test "zix http3: router, pathParam is null for an unknown name" {
    tl_params = &.{};

    try std.testing.expect(pathParam("id") == null);
}

test "zix http3: router, dispatch matches an exact route" {
    const res = try testDispatch(TestRoutes, "/");

    try std.testing.expectEqualStrings("home", res.body);
}

test "zix http3: router, dispatch ignores the query string" {
    const res = try testDispatch(TestRoutes, "/?a=1&b=1");

    try std.testing.expectEqualStrings("home", res.body);
}

test "zix http3: router, dispatch reads a path param" {
    const res = try testDispatch(TestRoutes, "/users/bob?x=1");

    try std.testing.expectEqualStrings("bob", res.body);
}

test "zix http3: router, dispatch picks the longest prefix" {
    const short = try testDispatch(TestRoutes, "/static/app.css");
    const long = try testDispatch(TestRoutes, "/static/js/app.js");

    try std.testing.expectEqualStrings("static", short.body);
    try std.testing.expectEqualStrings("static-js", long.body);
}

test "zix http3: router, a prefix matches only at a segment boundary" {
    const res = try testDispatch(TestRoutes, "/staticx");

    try std.testing.expectEqual(@as(u16, 404), res.status);
}

test "zix http3: router, dispatch answers 404" {
    const res = try testDispatch(TestRoutes, "/nope");

    try std.testing.expectEqual(@as(u16, 404), res.status);
    try std.testing.expectEqualStrings("Not Found", res.body);
    try std.testing.expect(res.sent);
}

test "zix http3: router, sizes the param store to the largest route" {
    const R = Router(&[_]Route{
        .{
            .path = "/a/:x",
            .handler = testHome,
            .kind = .PARAM,
        },
        .{
            .path = "/b/:x/:y/:z",
            .handler = testHome,
            .kind = .PARAM,
        },
    });

    try std.testing.expectEqual(@as(usize, 3), storeLen(R));
}

test "zix http3: router, sizes the param store to zero without a param route" {
    const R = Router(&[_]Route{
        .{
            .path = "/",
            .handler = testHome,
        },
    });

    try std.testing.expectEqual(@as(usize, 0), storeLen(R));
}

test "zix http3: router, dispatch captures more than 8 params" {
    const R = Router(&[_]Route{
        .{
            .path = TEN_PARAM_PATTERN,
            .handler = testLastParam,
            .kind = .PARAM,
        },
    });
    const res = try testDispatch(R, "/a/1/2/3/4/5/6/7/8/9/ten");

    try std.testing.expectEqualStrings("ten", res.body);
}

test "zix http3: router, an unmatched path is served from the static cache" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try testWriteFixture(&tmp, "doc.html", "<h1>h3 from cache</h1>");

    _ = try StaticCacheRegistry.shared.install(32, 60_000);
    defer StaticCacheRegistry.shared.shutdown(std.testing.io);

    var root_buf: [64]u8 = undefined;
    var res: Response = .{};
    var ctx = testStaticContext(try testFixtureRoot(&tmp, &root_buf));

    try testDispatchIn("/doc.html", &res, &ctx);

    try std.testing.expectEqual(@as(u16, 200), res.status);
    try std.testing.expectEqualStrings("<h1>h3 from cache</h1>", res.body);
    try std.testing.expectEqualStrings("text/html", res.content_type);
    try std.testing.expect(ctx.static_slot != null);

    static.releasePin(ctx.static_slot);
}

test "zix http3: router, an unmatched path without a file answers 404" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    _ = try StaticCacheRegistry.shared.install(32, 60_000);
    defer StaticCacheRegistry.shared.shutdown(std.testing.io);

    var root_buf: [64]u8 = undefined;
    var res: Response = .{};
    var ctx = testStaticContext(try testFixtureRoot(&tmp, &root_buf));

    try testDispatchIn("/absent.html", &res, &ctx);

    try std.testing.expectEqual(@as(u16, 404), res.status);
    try std.testing.expect(ctx.static_slot == null);
}

test "zix http3: router, a routed path stays ahead of the static fallback" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try testWriteFixture(&tmp, "index.html", "the static file");

    _ = try StaticCacheRegistry.shared.install(32, 60_000);
    defer StaticCacheRegistry.shared.shutdown(std.testing.io);

    var root_buf: [64]u8 = undefined;
    var res: Response = .{};
    var ctx = testStaticContext(try testFixtureRoot(&tmp, &root_buf));

    try testDispatchIn("/", &res, &ctx);

    try std.testing.expectEqualStrings("home", res.body);
    try std.testing.expect(ctx.static_slot == null);
}

test "zix http3: router, a static path with the cache off answers 404" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try testWriteFixture(&tmp, "present.txt", "this file exists");
    try std.testing.expect(StaticCacheRegistry.shared.instance() == null);

    var root_buf: [64]u8 = undefined;
    var res: Response = .{};
    var ctx = testStaticContext(try testFixtureRoot(&tmp, &root_buf));

    try testDispatchIn("/present.txt", &res, &ctx);

    try std.testing.expectEqual(@as(u16, 404), res.status);
    try std.testing.expect(ctx.static_slot == null);
}

test "zix http3: router, dispatch hands the handler the request body" {
    const req: Request = .{
        .method = "POST",
        .path = "/upload",
        .body = "hello",
        .body_received = 5,
    };
    var res: Response = .{};
    var ctx = testStaticContext("");

    try TestRoutes.dispatch(&req, &res, &ctx);

    try std.testing.expectEqual(@as(u16, 200), res.status);
    try std.testing.expectEqualStrings("hello", res.body);
}

test "zix http3: router, a partly arrived body lets the handler answer 400" {
    const req: Request = .{
        .method = "POST",
        .path = "/upload",
        .body = "he",
        .body_received = 5,
        .body_complete = false,
    };
    var res: Response = .{};
    var ctx = testStaticContext("");

    try TestRoutes.dispatch(&req, &res, &ctx);

    try std.testing.expectEqual(@as(u16, 400), res.status);
    try std.testing.expectEqualStrings("incomplete body", res.body);
}

test "zix http3: router, a bodyless request is not incomplete" {
    const req: Request = .{
        .method = "GET",
        .path = "/upload",
    };
    var res: Response = .{};
    var ctx = testStaticContext("");

    try TestRoutes.dispatch(&req, &res, &ctx);

    try std.testing.expectEqual(@as(u16, 200), res.status);
    try std.testing.expectEqual(@as(usize, 0), res.body.len);
}

