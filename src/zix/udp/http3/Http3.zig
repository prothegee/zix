//! ZIX Http3
//!
//! ### file: src/zix/udp/http3/Http3.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The zix.Http3 namespace: the server surface and the low-level QUIC, QPACK,
//! and HTTP/3 primitive namespaces.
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
const tlz = @import("tlz");
const router = @import("router.zig");

// --------------------------------------------------------- //
// Public:

/// HTTP/3 server: the handler and the config, run serves them.
///
/// Usage:
/// ```zig
/// var server = zix.Http3.Server.init(Routes.dispatch, .{
///     .io = io,
///     .allocator = allocator,
///     .ip = "0.0.0.0",
///     .port = 8443,
///     .tls = &tls,
///     .dispatch_model = .EPOLL,
/// });
/// defer server.deinit();
///
/// try server.run();
/// ```
pub const Server = @import("Server.zig");
/// Application handler type: fn (req, res, ctx) anyerror!void.
pub const HandlerFn = @import("handler.zig").HandlerFn;
/// A decoded HTTP/3 request.
pub const Request = @import("Request.zig");
/// The response a handler fills.
pub const Response = @import("Response.zig");
/// Per-request env: stream ID, deadline, io, scratch allocator.
pub const Context = @import("Context.zig");
/// The content coding a handler sets on its response body.
pub const ContentEncoding = @import("content_encoding.zig").ContentEncoding;
/// Server config: address, TLS, dispatch model, limits, logger.
pub const ServerConfig = @import("Config.zig");
/// Dispatch model.
pub const DispatchModel = @import("../../shared/dispatch.zig").Model;
/// Comptime router factory.
pub const Router = router.Router;
/// One route of a Router.
pub const Route = router.Route;
/// The captured :param of the matched route.
pub const pathParam = router.pathParam;

/// QUIC Initial secrets, AEAD keys, and header protection (RFC 9001 5).
pub const crypto = @import("quic/crypto.zig");
/// Packet protection: open and seal Initial, Handshake, and 1-RTT packets.
pub const protection = @import("quic/protection.zig");
/// QUIC handshake and application key schedule.
pub const keyschedule = @import("quic/keyschedule.zig");
/// QPACK field section codec (RFC 9204).
pub const qpack = @import("h3/qpack/qpack.zig");
/// HPACK/QPACK Huffman codec.
pub const huffman = @import("h3/qpack/huffman.zig");
/// QUIC packet headers.
pub const packet = @import("quic/packet.zig");
/// QUIC variable-length integers.
pub const varint = @import("quic/varint.zig");
/// QUIC frames.
pub const frame = @import("quic/frame.zig");
/// QUIC-TLS glue: CRYPTO reassembly, key usage, 0-RTT policy.
pub const quic_tls = @import("quic/quic_tls.zig");
/// The ServerHello Initial packet.
pub const serverhello = @import("quic/serverhello.zig");
/// The server Handshake flight.
pub const flight = @import("quic/flight.zig");
/// QUIC transport parameters.
pub const transport_params = @import("quic/transport_params.zig");
/// HTTP/3 frames, control stream, and message rules (RFC 9114).
pub const h3 = @import("h3/h3.zig");
/// ACK, flow control, and path frames.
pub const flow = @import("quic/flow.zig");
/// Connection close and anti-amplification.
pub const close = @import("quic/close.zig");
/// RTT estimation, loss detection, and congestion control (RFC 9002).
pub const recovery = @import("quic/recovery.zig");
/// Connection ID demultiplexing table.
pub const demux = @import("quic/demux.zig");
/// Stream IDs, states, and connection ID pool.
pub const stream = @import("quic/stream.zig");
/// HTTP/3 request stream decoding.
pub const request = @import("h3/request.zig");
/// Request stream reassembly.
pub const reassembly = @import("h3/reassembly/reassembly.zig");
/// HTTP/3 response framing.
pub const response = @import("h3/response.zig");
/// The tlz TLS 1.3 key schedule (D1).
pub const tls_key_schedule = tlz.key_schedule;
/// The tlz TLS 1.3 handshake messages (D1).
pub const tls_handshake = tlz.handshake;

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const Http3 = @This();

fn testNoop(_: *const Http3.Request, _: *Http3.Response, _: *Http3.Context) anyerror!void {}

test "zix http3: Http3, Server builds from a handler" {
    const server = Http3.Server.init(testNoop, .{
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        .ip = "127.0.0.1",
        .port = 9063,
        .dispatch_model = .ASYNC,
    });

    try std.testing.expect(server.handler == testNoop);
}

test "zix http3: Http3, ServerConfig is the Config record" {
    try std.testing.expect(Http3.ServerConfig == @import("Config.zig"));
}

test "zix http3: Http3, DispatchModel is the shared model" {
    try std.testing.expect(Http3.DispatchModel == @import("../../shared/dispatch.zig").Model);
}

test "zix http3: Http3, ContentEncoding keeps the old tag names" {
    try std.testing.expect(@hasField(Http3.ContentEncoding, "identity"));
    try std.testing.expect(@hasField(Http3.ContentEncoding, "gzip"));
    try std.testing.expect(@hasField(Http3.ContentEncoding, "br"));
}

test "zix http3: Http3, Router builds a dispatch handler" {
    const Routes = Http3.Router(&[_]Http3.Route{
        .{
            .path = "/",
            .handler = testNoop,
        },
    });
    const handler: Http3.HandlerFn = Routes.dispatch;

    try std.testing.expect(handler == Routes.dispatch);
}

test "zix http3: Http3, primitive namespaces keep their member names" {
    try std.testing.expect(@hasDecl(Http3.varint, "read"));
    try std.testing.expect(@hasDecl(Http3.packet, "parseLongHeader"));
    try std.testing.expect(@hasDecl(Http3.protection, "openInitial"));
    try std.testing.expect(@hasDecl(Http3.huffman, "decode"));
    try std.testing.expect(@hasDecl(Http3.demux, "Table"));
    try std.testing.expect(@hasDecl(Http3.request, "parseRequests"));
    try std.testing.expect(@hasDecl(Http3.response, "buildRequestStreamContent"));
    try std.testing.expect(@hasDecl(Http3.reassembly, "Pool"));
}

test "zix http3: Http3, tls modules are the tlz exports" {
    try std.testing.expect(Http3.tls_key_schedule == tlz.key_schedule);
    try std.testing.expect(Http3.tls_handshake == tlz.handshake);
}

