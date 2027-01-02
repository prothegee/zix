//! ZIX example webrtc file transfer
//!
//! ### file: examples/webrtc/webrtc_file_transfer.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A file goes up one data channel in chunks, and the byte count comes back down the
//! same channel. Nothing is written to disk.
//!
//! ### note:
//!
//! Load the page by the network address of this machine, not localhost: the answer
//! publishes the address the page was loaded from, and a browser does not pair with a
//! loopback candidate. `ip -4 -o addr show` lists the addresses.
//!
//! The page sends until its send queue is deep, waits for it to drain, and carries on.
//! The exchange:
//!
//! - "start" from the page: the count goes back to zero, the answer is "ready"
//! - a binary message: one piece of the file, the answer is "ack <bytes>"
//! - "done" from the page: the last piece was sent, the answer is "done <bytes>"
//!
//! The transfer table has no lock. That holds because .ASYNC runs exactly one worker.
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

// Every interface: the answer names the address a browser reached this process on.
// UDP and TCP share the port number.
const IP: []const u8 = "0.0.0.0";
const PORT: u16 = 9086;
/// What the answer names when the browser gave no address, "localhost" for example.
const FALLBACK_IP: []const u8 = "127.0.0.1";
const KERNEL_BACKLOG: u31 = 128;
/// An offer with every codec and a dozen candidates is a few kilobytes.
const MAX_RECV_BUF: usize = 16 * 1024;

// Loaded per request, so an edited page shows up on a browser refresh. The path
// is relative: run this example from the repository root.
const PAGE_PATH: []const u8 = "templates/html/webrtc_file_transfer.html";
const MAX_PAGE_BYTES: usize = 64 * 1024;

// Published in every answer. The password signs the connectivity checks of each
// browser and needs at least 22 characters (RFC 8445 5.3).
const LOCAL_UFRAG: []const u8 = "zixfile";
const LOCAL_PASSWORD: []const u8 = "zixfilepasswordaaaaaaa";

// The DTLS suite is ECDHE-ECDSA, so the key has to be P-256.
const CERT: []const u8 = "examples/certs/ecdsa_p256_cert.pem";
const KEY: []const u8 = "examples/certs/ecdsa_p256_key.pem";

/// Transfers in flight at once, one per browser.
const MAX_TRANSFERS: usize = 8;

// What the page sends, and what goes back.
const START: []const u8 = "start";
const DONE: []const u8 = "done";
const READY: []const u8 = "ready";
const NO_ROOM: []const u8 = "error no room for another transfer";
const NOT_STARTED: []const u8 = "error send start first";
const UNKNOWN: []const u8 = "error unknown request";

/// Holds "done 18446744073709551615", the longest count this sends.
const MAX_REPLY_BYTES: usize = 32;

// --------------------------------------------------------- //

/// The hash of the certificate, published in every answer. Set in main before a
/// server starts.
var fingerprint: zix.Webrtc.sdp_fingerprint.Fingerprint = undefined;

/// FALLBACK_IP, parsed in main before a server starts.
var fallback_address: std.Io.net.IpAddress = undefined;

/// The host part of a Host header, its port cut off. An IPv6 host is bracketed.
fn hostName(host: []const u8) []const u8 {
    if (host.len > 0 and host[0] == '[') {
        const close = std.mem.indexOfScalar(u8, host, ']') orelse return host;

        return host[1..close];
    }

    const colon = std.mem.indexOfScalar(u8, host, ':') orelse return host;

    return host[0..colon];
}

/// An address as text, or null when it is a name.
fn parseAddress(text: []const u8) ?std.Io.net.IpAddress {
    return std.Io.net.IpAddress.parse(text, PORT) catch |err| switch (err) {
        else => null,
    };
}

/// The address published as the one candidate of this peer: the one the browser
/// loaded the page from, which it can route to by definition.
fn advertisedAddress(req: *zix.Http1.Request) std.Io.net.IpAddress {
    const host = req.header("host") orelse return fallback_address;

    return parseAddress(hostName(host)) orelse fallback_address;
}

/// A fresh session id (RFC 8829 5.2.1). Masked because a browser reads the field as a
/// signed 64-bit integer.
fn sessionId(io: std.Io) !u64 {
    var bytes: [8]u8 = undefined;
    try io.randomSecure(&bytes);

    return std.mem.readInt(u64, &bytes, .big) & zix.Webrtc.sdp_answer.MAX_SESSION_ID;
}

/// Answer a JSON error with status.
fn sendError(
    res: *zix.Http1.Response,
    status: zix.Http1.Status.Code,
    body: []const u8,
) !void {
    res.setStatus(status);

    try res.sendJson(body);
}

// --------------------------------------------------------- //

/// One transfer: whose it is, and how much of it has arrived.
const Transfer = struct {
    address: std.Io.net.IpAddress = undefined,
    active: bool = false,
    received: u64 = 0,
};

var transfers: [MAX_TRANSFERS]Transfer = @splat(.{});

/// The transfer of a peer, or null when it has none.
fn transferFor(address: std.Io.net.IpAddress) ?*Transfer {
    for (&transfers) |*entry| {
        if (entry.active and entry.address.eql(&address)) return entry;
    }

    return null;
}

fn freeTransfer() ?*Transfer {
    for (&transfers) |*entry| {
        if (!entry.active) return entry;
    }

    return null;
}

/// Start counting from zero for a peer, or false when every slot is taken.
fn beginTransfer(address: std.Io.net.IpAddress) bool {
    const entry = transferFor(address) orelse freeTransfer() orelse return false;
    entry.* = .{
        .address = address,
        .active = true,
    };

    return true;
}

/// Free the slot of a peer, after a finished transfer or a closed channel.
fn endTransfer(address: std.Io.net.IpAddress) void {
    const entry = transferFor(address) orelse return;
    entry.active = false;
}

// --------------------------------------------------------- //

/// Send a word and a byte count.
fn sendCount(
    ctx: *zix.Webrtc.Context,
    channel: u16,
    comptime word: []const u8,
    received: u64,
) !void {
    var buf: [MAX_REPLY_BYTES]u8 = undefined;
    const reply = try std.fmt.bufPrint(&buf, word ++ " {d}", .{received});

    try ctx.send(channel, .STRING, reply);
}

// A piece of the file. Only its length is kept.
fn onChunk(message: zix.Webrtc.Message, ctx: *zix.Webrtc.Context) !void {
    const transfer = transferFor(ctx.address) orelse {
        return ctx.send(message.channel, .STRING, NOT_STARTED);
    };
    transfer.received += message.payload.len;

    try sendCount(ctx, message.channel, "ack", transfer.received);
}

// "start" and "done", the two words around the file.
fn onRequest(message: zix.Webrtc.Message, ctx: *zix.Webrtc.Context) !void {
    if (std.mem.eql(u8, message.payload, START)) {
        const reply = if (beginTransfer(ctx.address)) READY else NO_ROOM;

        return ctx.send(message.channel, .STRING, reply);
    }

    if (!std.mem.eql(u8, message.payload, DONE)) {
        return ctx.send(message.channel, .STRING, UNKNOWN);
    }

    const transfer = transferFor(ctx.address) orelse {
        return ctx.send(message.channel, .STRING, NOT_STARTED);
    };
    const received = transfer.received;
    endTransfer(ctx.address);

    std.log.info("transfer finished, {d} bytes", .{received});

    try sendCount(ctx, message.channel, "done", received);
}

fn onEvent(event: zix.Webrtc.Event, ctx: *zix.Webrtc.Context) !void {
    switch (event) {
        .CHANNEL_OPEN => |channel| std.log.info("channel {d} open", .{channel}),
        .CHANNEL_CLOSED => |channel| {
            endTransfer(ctx.address);

            std.log.info("channel {d} closed", .{channel});
        },
        .MESSAGE => |message| switch (message.kind) {
            .STRING => try onRequest(message, ctx),
            .BINARY => try onChunk(message, ctx),
        },
    }
}

// Runs the WebRTC peer for the process lifetime, next to the page server.
fn peerTask(config: zix.Webrtc.ServerConfig) void {
    var server = zix.Webrtc.Server.init(onEvent, config);
    defer server.deinit();

    server.run() catch |err| std.log.err("webrtc peer stopped: {s}", .{@errorName(err)});
}

// --------------------------------------------------------- //

// POST /offer
// The offer of the browser in, the answer of this peer out, both plain SDP. An
// ice-lite answerer has one candidate and nothing to trickle, so one POST is the
// whole signalling.
fn offerHandler(
    req: *zix.Http1.Request,
    res: *zix.Http1.Response,
    ctx: *zix.Http1.Context,
) !void {
    if (req.method() != .POST) {
        return sendError(
            res,
            .METHOD_NOT_ALLOWED,
            "{\"error\":\"post an sdp offer here\"}",
        );
    }

    const offered = zix.Webrtc.sdp_offer.read(req.body()) catch |err| {
        std.log.warn("offer refused: {s}", .{@errorName(err)});

        return sendError(
            res,
            .BAD_REQUEST,
            "{\"error\":\"that is not an offer this peer can answer\"}",
        );
    };

    var out: [zix.Webrtc.sdp_answer.MAX_ANSWER_BYTES]u8 = undefined;
    const answer = zix.Webrtc.sdp_answer.write(&out, offered, .{
        .ice_ufrag = LOCAL_UFRAG,
        .ice_pwd = LOCAL_PASSWORD,
        .fingerprint = fingerprint,
        .address = advertisedAddress(req),
        .session_id = try sessionId(ctx.io),
    }) catch |err| {
        std.log.warn("answer refused: {s}", .{@errorName(err)});

        return sendError(
            res,
            .BAD_REQUEST,
            "{\"error\":\"that offer leaves this peer no role it can take\"}",
        );
    };

    try res.sendText(answer.text);
}

// GET /
// The page that picks a file and sends it.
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

// --------------------------------------------------------- //

const Routes = zix.Http1.Router(&[_]zix.Http1.Route{
    .{
        .path = "/offer",
        .handler = offerHandler,
    },
    .{
        .path = "/",
        .handler = pageHandler,
    },
});

// Usage (from the repository root):
// zig build zix-example-webrtc
// ./zig-out/bin/zix-example-webrtc_file_transfer-<triplet>-<mode>
// browser: http://<network address of this machine>:9086/
pub fn main(init: std.process.Init) !void {
    const allocator = std.heap.smp_allocator;

    // The engine reports each peer, handshake, and refusal through the logger.
    var logger = try zix.Logger.init(allocator, .{
        .console = .ALWAYS,
        .console_min_level = .INFO,
    });
    defer logger.deinit();

    var tls = try zix.tlz.Context.init(allocator, init.io, .{
        .cert_path = CERT,
        .key_path = KEY,
    });
    defer tls.deinit();

    fingerprint = zix.Webrtc.sdp_fingerprint.compute(tls.cert_der, .SHA_256);
    fallback_address = try std.Io.net.IpAddress.parse(FALLBACK_IP, PORT);

    const peer_config: zix.Webrtc.ServerConfig = .{
        .io = init.io,
        .allocator = allocator,
        .ip = IP,
        .port = PORT,
        // One worker, so the whole room is in one place. See the note above.
        .dispatch_model = .ASYNC,
        .ice_ufrag = LOCAL_UFRAG,
        .ice_password = LOCAL_PASSWORD,
        // Every browser draws its own ufrag, and proves itself with the password.
        .accept_any_peer_ice_ufrag = true,
        .tls = &tls,
        .logger = &logger,
    };

    _ = try init.io.concurrent(peerTask, .{peer_config});

    var server = zix.Http1.Server.init(Routes.dispatch, .{
        .io = init.io,
        .ip = IP,
        .port = PORT,
        .dispatch_model = .ASYNC,
        .kernel_backlog = KERNEL_BACKLOG,
        .max_recv_buf = MAX_RECV_BUF,
    });
    defer server.deinit();

    std.log.info("webrtc file transfer on udp and tcp {s}:{d}", .{ IP, PORT });

    try server.run();
}

