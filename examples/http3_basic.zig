//! ZIX example http3 basic
//!
//! ### file: examples/http3_basic.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! HTTP/3 (QUIC) server with five routes: a greeting, a query sum, a large
//! multi-packet body, a brotli negotiated body, and a request body echo.
//!
//! ### note:
//!
//! QUIC needs TLS 1.3, run() rejects a null config.tls. Run it from the repo
//! root so the demo certificate path resolves.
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
const zix = @import("zix");

// --------------------------------------------------------- //

const IP:[]const u8 = "127.0.0.1";
const PORT:u16 = 9063;
const DISPATCH_MODEL:zix.Http3.DispatchModel = .ASYNC;
// Demo certificate (SAN localhost, 127.0.0.1). For a real domain, point CERT and
// KEY at the certbot files:
// CERT: /etc/letsencrypt/live/sub.domain.tld/fullchain.pem
// KEY: /etc/letsencrypt/live/sub.domain.tld/privkey.pem
const CERT:[]const u8 = "examples/certs/ecdsa_p256_cert.pem";
const KEY:[]const u8 = "examples/certs/ecdsa_p256_key.pem";

// A 256 KiB body, static for the process lifetime: an HTTP/3 body outlives the
// handler, the engine reads it again for every packet and retransmission.
const BIG_BODY: [262144]u8 = @splat('Z');

// --------------------------------------------------------- //

// Per-worker scratch, thread-local so the slice handed to res.send outlives
// the handler call.
threadlocal var sum_buf: [32]u8 = undefined;
threadlocal var echo_buf: [256]u8 = undefined;

// The brotli form of NEGOTIATED_BODY, built once at startup.
var g_br_body: []const u8 = "";

fn repeatComptime(comptime unit: []const u8, comptime times: usize) []const u8 {
    comptime {
        var out: []const u8 = "";
        for (0..times) |_| out = out ++ unit;

        return out;
    }
}

const NEGOTIATED_BODY: []const u8 =
    repeatComptime("zix HTTP/3 content negotiation demo line. ", 64);

// Parse `?...&name=<int>&...` out of a request path.
fn queryInt(path: []const u8, name: []const u8) ?i64 {
    const query_at = std.mem.indexOfScalar(u8, path, '?') orelse return null;

    var it = std.mem.splitScalar(u8, path[query_at + 1 ..], '&');
    while (it.next()) |pair| {
        const eq = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
        if (!std.mem.eql(u8, pair[0..eq], name)) continue;

        return std.fmt.parseInt(i64, pair[eq + 1 ..], 10) catch |err| switch (err) {
            error.Overflow, error.InvalidCharacter => null,
        };
    }

    return null;
}

// --------------------------------------------------------- //

// curl usage: curl --http3-only -k https://127.0.0.1:9063/
fn home(_: *const zix.Http3.Request, res: *zix.Http3.Response, _: *zix.Http3.Context) !void {
    res.send("hello over http/3\n");
}

// curl usage: curl --http3-only -k "https://127.0.0.1:9063/baseline2?a=20&b=22"
fn baseline(
    req: *const zix.Http3.Request,
    res: *zix.Http3.Response,
    _: *zix.Http3.Context,
) !void {
    const a = queryInt(req.path, "a") orelse 0;
    const b = queryInt(req.path, "b") orelse 0;

    const text = std.fmt.bufPrint(&sum_buf, "{d}", .{a +| b}) catch |err| switch (err) {
        error.NoSpaceLeft => "0",
    };
    res.send(text);
}

// curl usage:
// curl --http3-only -k https://127.0.0.1:9063/big -o /dev/null -w '%{size_download}\n'
fn big(_: *const zix.Http3.Request, res: *zix.Http3.Response, _: *zix.Http3.Context) !void {
    res.send(&BIG_BODY);
}

// curl usage: curl --http3-only -k --compressed -D- https://127.0.0.1:9063/negotiated
fn negotiated(
    req: *const zix.Http3.Request,
    res: *zix.Http3.Response,
    _: *zix.Http3.Context,
) !void {
    if (g_br_body.len != 0 and std.mem.indexOf(u8, req.accept_encoding, "br") != null) {
        res.setContentEncoding(.br);
        res.send(g_br_body);

        return;
    }

    res.send(NEGOTIATED_BODY);
}

// Body bytes received, whether that was all of them, then the body itself
// ("2:whole:20" for a body of "20").
// curl usage: curl --http3-only -k -X POST --data-binary '20' https://127.0.0.1:9063/echo
fn echo(req: *const zix.Http3.Request, res: *zix.Http3.Response, _: *zix.Http3.Context) !void {
    const room = echo_buf.len - 32;
    const shown = req.body[0..@min(req.body.len, room)];

    const text = std.fmt.bufPrint(&echo_buf, "{d}:{s}:{s}", .{
        req.bodyReceived(),
        if (req.bodyComplete()) "whole" else "cut",
        shown,
    }) catch |err| switch (err) {
        error.NoSpaceLeft => "0:cut:",
    };
    res.send(text);
}

// --------------------------------------------------------- //

const Routes = zix.Http3.Router(&[_]zix.Http3.Route{
    .{
        .path = "/",
        .handler = home,
    },
    .{
        .path = "/baseline2",
        .handler = baseline,
    },
    .{
        .path = "/big",
        .handler = big,
    },
    .{
        .path = "/negotiated",
        .handler = negotiated,
    },
    .{
        .path = "/echo",
        .handler = echo,
    },
});

pub fn main(init: std.process.Init) !void {
    g_br_body = zix.utils.compression.encode(
        std.heap.smp_allocator,
        .BR,
        NEGOTIATED_BODY,
        .DEFAULT,
    ) catch |err| switch (err) {
        // Identity stays available for every client.
        else => "",
    };

    var tls = try zix.tlz.Context.init(std.heap.smp_allocator, init.io, .{
        .cert_path = CERT,
        .key_path = KEY,
    });
    defer tls.deinit();

    var server = zix.Http3.Server.init(Routes.dispatch, .{
        .io = init.io,
        .allocator = std.heap.smp_allocator,
        .ip = IP,
        .port = PORT,
        .dispatch_model = DISPATCH_MODEL,
        .tls = &tls,
    });
    defer server.deinit();

    try server.run();
}

