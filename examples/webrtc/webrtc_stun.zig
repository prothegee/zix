//! ZIX example webrtc stun
//!
//! ### file: examples/webrtc/webrtc_stun.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A STUN binding server (RFC 8489 11) and the page that asks a browser to use it. A
//! peer sends a binding request and gets back the address it arrived from.
//!
//! ### note:
//!
//! Load the page by the network address of this machine, not localhost: a browser does
//! not send a binding request to a loopback server. `ip -4 -o addr show` lists the
//! addresses.
//!
//! This runs on the raw UDP surface, not on the WebRTC engine. A binding request needs
//! no session, only a handler over datagrams. The connectivity checks of a session are
//! STUN too, but they are authenticated and go to the peer, not here.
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

// Every interface, see the note above. UDP and TCP share the port number.
const IP: []const u8 = "0.0.0.0";
const PORT: u16 = 9082;
const KERNEL_BACKLOG: u31 = 128;

// Loaded per request, so an edited page shows up on a browser refresh. The path
// is relative: run this example from the repository root.
const PAGE_PATH: []const u8 = "templates/html/webrtc_stun.html";
const MAX_PAGE_BYTES: usize = 64 * 1024;

// --------------------------------------------------------- //

// One datagram, one answer. Anything that is not a binding request gets no reply
// (RFC 8489 6.3).
fn onDatagram(
    datagram: []const u8,
    peer: *const std.Io.net.IpAddress,
    sink: *zix.Udp.Sink,
) void {
    var out: [zix.Webrtc.stun_binding.MAX_RESPONSE_BYTES]u8 = undefined;
    const reply = zix.Webrtc.stun_binding.respond(datagram, peer, &out) orelse return;

    sink.reply(reply);
}

const BindingServer = zix.Udp.Raw(onDatagram);

// GET /
// The page that points a browser at the binding server.
fn pageHandler(
    _: *zix.Http1.Request,
    res: *zix.Http1.Response,
    ctx: *zix.Http1.Context,
) !void {
    const page = try zix.utils.File.load(ctx.io, ctx.allocator, PAGE_PATH, MAX_PAGE_BYTES);
    defer ctx.allocator.free(page);

    res.setContentType(.TEXT_HTML);

    try res.send(page);
}

const Routes = zix.Http1.Router(&[_]zix.Http1.Route{
    .{
        .path = "/",
        .handler = pageHandler,
    },
});

// Serves the page for the process lifetime, next to the binding server.
fn pageTask(io: std.Io) void {
    var server = zix.Http1.Server.init(Routes.dispatch, .{
        .io = io,
        .ip = IP,
        .port = PORT,
        .dispatch_model = .ASYNC,
        .kernel_backlog = KERNEL_BACKLOG,
    });
    defer server.deinit();

    server.run() catch |err| std.log.err("page server stopped: {s}", .{@errorName(err)});
}

// --------------------------------------------------------- //

// Usage (from the repository root):
// zig build zix-example-webrtc
// ./zig-out/bin/zix-example-webrtc_stun-<triplet>-<mode>
// browser: http://<network address of this machine>:9082/
pub fn main(init: std.process.Init) !void {
    _ = try init.io.concurrent(pageTask, .{init.io});

    var server = try BindingServer.init(.{
        .io = init.io,
        .allocator = std.heap.smp_allocator,
        .ip = IP,
        .port = PORT,
        .allow_args = false,
        .dispatch_model = .ASYNC,
        .max_recv_buf = 1500,
    }, init.minimal.args);
    defer server.deinit();

    std.log.info("stun on udp {s}:{d}, page on tcp {d}", .{ IP, PORT, PORT });

    try server.run();
}

