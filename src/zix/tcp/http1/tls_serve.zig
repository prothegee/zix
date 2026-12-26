//! ZIX http1 tls serve
//!
//! ### file: src/zix/tcp/http1/tls_serve.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What every https/1.1 connection shares: run a handler into a buffer, and
//! read the Host header to check it against the certificate.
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
const handler_mod = @import("handler.zig");
const HandlerFn = handler_mod.HandlerFn;
const ParsedHead = @import("ParsedHead.zig");
const RespSink = @import("RespSink.zig");
const TlsStreamSink = @import("TlsStreamSink.zig");
const writer = @import("writer.zig");
const HandlerResult = @import("tls_serve/HandlerResult.zig");

// --------------------------------------------------------- //
// Public:

/// ZIX Http1 TLS serve error
pub const Error = error {
    /// The response outgrew its buffer and there is no stream to spill into
    ZixHttp1_TlsServe_ResponseTooLarge,
    /// The handler began a stream with no TLS stream armed
    ZixHttp1_TlsServe_StreamingNotSupported,
};

/// Run the handler with a response sink installed and return what is staged.
///
/// Note:
/// - spill keeps out a staging buffer, not a ceiling: a response past out
///   leaves through the TLS stream sink while it renders. The returned bytes are
///   only the tail still staged. null keeps out as a hard limit.
/// - A handler that calls beginStream detaches the sink. With a TLS stream
///   armed it streamed already, reported as streamed.
///
/// Param:
/// handler_fn - HandlerFn (the route handler)
/// head - *const ParsedHead (the parsed request head)
/// body - []const u8 (the request body, empty when none)
/// fd - std.posix.fd_t (the connection, req.fd for the handler)
/// out - []u8 (response staging)
/// io - std.Io (handed to the handler)
/// spill - ?*TlsStreamSink (where a response past out goes, null caps at out)
///
/// Return:
/// - HandlerResult (the staged tail, or streamed)
/// - Error.ZixHttp1_TlsServe_ResponseTooLarge when the response outgrew out
/// - Error.ZixHttp1_TlsServe_StreamingNotSupported when no TLS stream is armed
pub fn runHandlerToBuffer(
    handler_fn: HandlerFn,
    head: *const ParsedHead,
    body: []const u8,
    fd: std.posix.fd_t,
    out: []u8,
    io: std.Io,
    spill: ?*TlsStreamSink,
) Error!HandlerResult {
    var sink: RespSink = .{
        .fd = fd,
        .buf = out,
        .spill = spill,
    };
    const prev = writer.tl_resp_sink;
    writer.tl_resp_sink = &sink;
    defer writer.tl_resp_sink = prev;

    var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
    defer arena.deinit();

    handler_mod.invokeHandler(handler_fn, head, body, fd, io, arena.allocator());

    if (writer.tl_resp_sink != &sink) {
        if (writer.tl_tls_stream != null) {
            return .{
                .bytes = &.{},
                .streamed = true,
            };
        }

        return Error.ZixHttp1_TlsServe_StreamingNotSupported;
    }

    if (sink.failed) return Error.ZixHttp1_TlsServe_ResponseTooLarge;

    return .{ .bytes = out[sink.off..sink.len] };
}

/// The Host header value (RFC 9112 3.2) from a request head.
///
/// Return:
/// - []const u8 (the trimmed value)
/// - null when there is no Host header
pub fn hostFromHead(head: []const u8) ?[]const u8 {
    var lines = std.mem.splitSequence(u8, head, "\r\n");
    _ = lines.next();

    while (lines.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const name = std.mem.trim(u8, line[0..colon], " \t");
        if (std.ascii.eqlIgnoreCase(name, "host")) {
            return std.mem.trim(u8, line[colon + 1 ..], " \t");
        }
    }

    return null;
}

/// Strip the port from a Host value: [::1]:443 to ::1, localhost:443 to
/// localhost. A bare host or a bare IPv6 literal is left as is.
pub fn stripPort(host: []const u8) []const u8 {
    if (host.len == 0) return host;

    if (host[0] == '[') {
        if (std.mem.indexOfScalar(u8, host, ']')) |close| return host[1..close];

        return host;
    }

    // One colon means host:port. A bare IPv6 literal has several.
    if (std.mem.indexOfScalar(u8, host, ':')) |first| {
        if (std.mem.lastIndexOfScalar(u8, host, ':').? == first) return host[0..first];
    }

    return host;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const head_mod = @import("head.zig");
const parser = @import("parser.zig");

fn sseHandler(
    req: *@import("Request.zig"),
    _: *@import("Response.zig"),
    _: *@import("Context.zig"),
) anyerror!void {
    writer.beginStream();
    try writer.writeAllFD(req.fd, "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\n");
    try writer.writeAllFD(req.fd, "data: hello\n\n");
}

fn lateStreamHandler(
    req: *@import("Request.zig"),
    _: *@import("Response.zig"),
    _: *@import("Context.zig"),
) anyerror!void {
    try writer.writeAllFD(req.fd, "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\n");
    writer.beginStream();
    try writer.writeAllFD(req.fd, "data: hello\n\n");
}

/// A body of the size named by the n query parameter, non-repeating.
fn sizedHandler(
    req: *@import("Request.zig"),
    res: *@import("Response.zig"),
    _: *@import("Context.zig"),
) anyerror!void {
    const raw = req.queryParam("n") orelse "16";
    const want = try std.fmt.parseInt(usize, raw, 10);

    var body: [8 * 1024]u8 = undefined;
    const len = @min(want, body.len);
    for (body[0..len], 0..) |*byte, index| byte.* = @intCast('!' + index % 90);

    try res.send(body[0..len]);
}

/// Capture stream: a streaming handler's writes land here. refuse stands in
/// for a connection that is already gone.
const CaptureStream = struct {
    buf: [4096]u8 = undefined,
    len: usize = 0,
    refuse: bool = false,

    fn write(ctx_ptr: *anyopaque, plaintext: []const u8) bool {
        const self: *CaptureStream = @ptrCast(@alignCast(ctx_ptr));
        if (self.refuse or self.len + plaintext.len > self.buf.len) return false;

        @memcpy(self.buf[self.len..][0..plaintext.len], plaintext);
        self.len += plaintext.len;

        return true;
    }
};

/// Render a sized response and return what the peer would see: the spilled
/// bytes, then the staged tail.
fn renderSized(
    want: usize,
    out: []u8,
    capture: *CaptureStream,
    spill: ?*TlsStreamSink,
    seen: []u8,
) ![]const u8 {
    var req_buf: [128]u8 = undefined;
    const req = try std.fmt.bufPrint(&req_buf, "GET /sized?n={d} HTTP/1.1\r\nHost: x\r\n\r\n", .{
        want,
    });
    const parsed = try parser.parseHead(req);

    head_mod.setDateHeader(false);
    defer head_mod.setDateHeader(true);

    const result = try runHandlerToBuffer(
        sizedHandler,
        &parsed.head,
        "",
        -1,
        out,
        std.testing.io,
        spill,
    );

    @memcpy(seen[0..capture.len], capture.buf[0..capture.len]);
    @memcpy(seen[capture.len..][0..result.bytes.len], result.bytes);

    return seen[0 .. capture.len + result.bytes.len];
}

test "zix http1: tls_serve, stripPort strips host:port" {
    try std.testing.expectEqualStrings("localhost", stripPort("localhost:9060"));
    try std.testing.expectEqualStrings("127.0.0.1", stripPort("127.0.0.1:443"));
}

test "zix http1: tls_serve, stripPort keeps a bare host" {
    try std.testing.expectEqualStrings("localhost", stripPort("localhost"));
    try std.testing.expectEqualStrings("", stripPort(""));
}

test "zix http1: tls_serve, stripPort unwraps bracketed IPv6" {
    try std.testing.expectEqualStrings("::1", stripPort("[::1]:443"));
    try std.testing.expectEqualStrings("[::1", stripPort("[::1"));
}

test "zix http1: tls_serve, stripPort keeps a bare IPv6 literal" {
    try std.testing.expectEqualStrings("::1", stripPort("::1"));
}

test "zix http1: tls_serve, hostFromHead extracts the Host header" {
    const head =
        "GET / HTTP/1.1\r\nUser-Agent: x\r\nHost: localhost:9060\r\nAccept: */*\r\n\r\n";

    try std.testing.expectEqualStrings("localhost:9060", hostFromHead(head).?);
}

test "zix http1: tls_serve, hostFromHead without Host is null" {
    try std.testing.expect(hostFromHead("GET / HTTP/1.1\r\nAccept: */*\r\n\r\n") == null);
}

test "zix http1: tls_serve, runHandlerToBuffer streams when the TLS stream is armed" {
    var capture: CaptureStream = .{};
    var stream_sink: TlsStreamSink = .{
        .ctx = &capture,
        .writeFn = CaptureStream.write,
        .fd = -1,
    };
    writer.tl_tls_stream = &stream_sink;
    defer writer.tl_tls_stream = null;

    const req = "GET /events HTTP/1.1\r\nHost: x\r\n\r\n";
    const parsed = try parser.parseHead(req);
    var out: [4096]u8 = undefined;

    const result = try runHandlerToBuffer(
        sseHandler,
        &parsed.head,
        "",
        -1,
        &out,
        std.testing.io,
        &stream_sink,
    );
    const wire = capture.buf[0..capture.len];

    try std.testing.expect(result.streamed);
    try std.testing.expect(std.mem.indexOf(u8, wire, "text/event-stream") != null);
    try std.testing.expect(std.mem.indexOf(u8, wire, "data: hello") != null);
}

test "zix http1: tls_serve, runHandlerToBuffer without a TLS stream is StreamingNotSupported" {
    const req = "GET /events HTTP/1.1\r\nHost: x\r\n\r\n";
    const parsed = try parser.parseHead(req);
    var out: [4096]u8 = undefined;

    const result = runHandlerToBuffer(
        sseHandler,
        &parsed.head,
        "",
        -1,
        &out,
        std.testing.io,
        null,
    );

    try std.testing.expectError(Error.ZixHttp1_TlsServe_StreamingNotSupported, result);
}

test "zix http1: tls_serve, runHandlerToBuffer spills past its staging buffer" {
    var capture: CaptureStream = .{};
    var stream_sink: TlsStreamSink = .{
        .ctx = &capture,
        .writeFn = CaptureStream.write,
        .fd = -1,
    };

    var out: [256]u8 = undefined;
    var seen: [1024]u8 = undefined;
    const response = try renderSized(600, &out, &capture, &stream_sink, &seen);

    const mark = std.mem.indexOf(u8, response, "\r\n\r\n").?;
    const body = response[mark + 4 ..];

    try std.testing.expect(stream_sink.wrote);
    try std.testing.expect(std.mem.indexOf(u8, response, "Content-Length: 600\r\n") != null);
    try std.testing.expectEqual(@as(usize, 600), body.len);
    for (body, 0..) |byte, index| {
        try std.testing.expectEqual(@as(u8, @intCast('!' + index % 90)), byte);
    }
}

test "zix http1: tls_serve, runHandlerToBuffer leaves a fitting response staged" {
    var capture: CaptureStream = .{};
    var stream_sink: TlsStreamSink = .{
        .ctx = &capture,
        .writeFn = CaptureStream.write,
        .fd = -1,
    };

    var out: [4096]u8 = undefined;
    var seen: [4096]u8 = undefined;
    const response = try renderSized(64, &out, &capture, &stream_sink, &seen);

    try std.testing.expect(!stream_sink.wrote);
    try std.testing.expectEqual(@as(usize, 0), capture.len);
    try std.testing.expect(std.mem.indexOf(u8, response, "Content-Length: 64\r\n") != null);
}

test "zix http1: tls_serve, runHandlerToBuffer without a spill caps at its buffer" {
    var capture: CaptureStream = .{};
    var out: [256]u8 = undefined;
    var seen: [1024]u8 = undefined;

    try std.testing.expectError(
        Error.ZixHttp1_TlsServe_ResponseTooLarge,
        renderSized(600, &out, &capture, null, &seen),
    );
}

test "zix http1: tls_serve, beginStream carries the bytes staged before it" {
    var capture: CaptureStream = .{};
    var stream_sink: TlsStreamSink = .{
        .ctx = &capture,
        .writeFn = CaptureStream.write,
        .fd = -1,
    };
    writer.tl_tls_stream = &stream_sink;
    defer writer.tl_tls_stream = null;

    const req = "GET /events HTTP/1.1\r\nHost: x\r\n\r\n";
    const parsed = try parser.parseHead(req);
    var out: [4096]u8 = undefined;

    const result = try runHandlerToBuffer(
        lateStreamHandler,
        &parsed.head,
        "",
        -1,
        &out,
        std.testing.io,
        &stream_sink,
    );
    const wire = capture.buf[0..capture.len];

    try std.testing.expect(result.streamed);
    try std.testing.expect(std.mem.startsWith(u8, wire, "HTTP/1.1 200 OK\r\n"));
    try std.testing.expect(std.mem.endsWith(u8, wire, "data: hello\n\n"));
}

test "zix http1: tls_serve, runHandlerToBuffer reports a spill that cannot reach the peer" {
    var capture: CaptureStream = .{ .refuse = true };
    var stream_sink: TlsStreamSink = .{
        .ctx = &capture,
        .writeFn = CaptureStream.write,
        .fd = -1,
    };

    var out: [256]u8 = undefined;
    var seen: [1024]u8 = undefined;

    try std.testing.expectError(
        Error.ZixHttp1_TlsServe_ResponseTooLarge,
        renderSized(600, &out, &capture, &stream_sink, &seen),
    );
    try std.testing.expect(stream_sink.failed);
    try std.testing.expect(!stream_sink.wrote);
}

