//! ZIX example http3 static
//!
//! ### file: examples/http3_static.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! HTTP/3 static file serving from public_dir: every path that matches no route
//! falls through to the static fallback.
//!
//! ### note:
//!
//! An HTTP/3 body outlives the handler, the pump reads it again for every
//! packet. Static serving therefore needs public_dir_cache_ttl_ms above 0, with
//! the cache off an unmatched path answers 404.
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
const PORT:u16 = 9078;
const DISPATCH_MODEL:zix.Http3.DispatchModel = .ASYNC;
// Demo certificate (SAN localhost, 127.0.0.1). For a real domain, point CERT and
// KEY at the certbot files:
// CERT: /etc/letsencrypt/live/sub.domain.tld/fullchain.pem
// KEY: /etc/letsencrypt/live/sub.domain.tld/privkey.pem
const CERT:[]const u8 = "examples/certs/ecdsa_p256_cert.pem";
const KEY:[]const u8 = "examples/certs/ecdsa_p256_key.pem";

const PUBLIC_DIR = "./public/h3";
// Required for static serving on this engine, see the note above.
const PUBLIC_DIR_CACHE_TTL_MS: u32 = 30_000;
const PUBLIC_DIR_CACHE_MAX_ENTRIES: u32 = 64;
// Large enough for the pump to fragment it across many packets.
const BIG_FILE_SIZE: usize = 256 * 1024;

// --------------------------------------------------------- //

fn writeFile(io: std.Io, path: []const u8, data: []const u8) void {
    std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = path,
        .data = data,
    }) catch |err| switch (err) {
        // A demo file that cannot be written answers 404.
        else => std.log.warn("could not write {s}: {s}", .{ path, @errorName(err) }),
    };
}

fn seedDemoFiles(io: std.Io) void {
    std.Io.Dir.cwd().createDirPath(io, PUBLIC_DIR) catch |err| switch (err) {
        // writeFile reports each file that cannot land.
        else => std.log.warn("could not create {s}: {s}", .{ PUBLIC_DIR, @errorName(err) }),
    };

    writeFile(io, PUBLIC_DIR ++ "/hello.txt", "served from public_dir over http/3\n");

    // A precompressed sibling pair. The bytes are plain text on purpose: this
    // shows which file is picked and which content-encoding is sent.
    writeFile(io, PUBLIC_DIR ++ "/app.js", "console.log('identity build');\n");
    writeFile(io, PUBLIC_DIR ++ "/app.js.br", "pretend-brotli\n");

    var big: [BIG_FILE_SIZE]u8 = undefined;
    for (&big, 0..) |*byte, index| byte.* = @intCast('a' + index % 26);
    writeFile(io, PUBLIC_DIR ++ "/big.bin", &big);
}

// --------------------------------------------------------- //

fn home(_: *const zix.Http3.Request, res: *zix.Http3.Response, _: *zix.Http3.Context) !void {
    res.send("try /hello.txt, /app.js and /big.bin\n");
}

// --------------------------------------------------------- //

// Only "/" is routed, everything else falls through to the static fallback.
//
// curl usage:
// curl --http3-only -k https://127.0.0.1:9078/hello.txt
// curl --http3-only -k --compressed -D- https://127.0.0.1:9078/app.js
// curl --http3-only -k https://127.0.0.1:9078/big.bin -o /dev/null -w '%{size_download}\n'
// curl --http3-only -k -o /dev/null -w '%{http_code}\n' https://127.0.0.1:9078/absent.txt
const Routes = zix.Http3.Router(&[_]zix.Http3.Route{
    .{
        .path = "/",
        .handler = home,
    },
});

pub fn main(init: std.process.Init) !void {
    seedDemoFiles(init.io);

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
        .public_dir = PUBLIC_DIR,
        .public_dir_cache_ttl_ms = PUBLIC_DIR_CACHE_TTL_MS,
        .public_dir_cache_max_entries = PUBLIC_DIR_CACHE_MAX_ENTRIES,
    });
    defer server.deinit();

    try server.run();
}

