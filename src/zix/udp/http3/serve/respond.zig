//! ZIX Http3 serve respond
//!
//! ### file: src/zix/udp/http3/serve/respond.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Turn a decrypted 1-RTT payload into responses: decide which request streams
//! are ready, run the handler, and queue or stream each response.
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
const Config = @import("../Config.zig");
const ConnId = @import("../quic/ConnId.zig");
const Connection = @import("../quic/Connection.zig");
const DecodedRequest = @import("../h3/DecodedRequest.zig");
const Ready = @import("ready.zig").Ready;
const ReplyPool = @import("../quic/ReplyPool.zig");
const Request = @import("../Request.zig");
const Response = @import("../Response.zig");
const SendBatch = @import("../../datagram/SendBatch.zig");
const StreamPiece = @import("../h3/StreamPiece.zig");
const clock = @import("../clock.zig");
const flight = @import("../quic/flight.zig");
const handler_mod = @import("../handler.zig");
const huffman = @import("../h3/qpack/huffman.zig");
const log = @import("../log.zig");
const maintenance = @import("maintenance.zig");
const pump = @import("pump.zig");
const reassembly = @import("../h3/reassembly/reassembly.zig");
const recovery = @import("../quic/recovery.zig");
const request = @import("../h3/request.zig");
const response = @import("../h3/response.zig");
const serve = @import("serve.zig");
const static = @import("../static.zig");

const HandlerFn = handler_mod.HandlerFn;

// --------------------------------------------------------- //
// Private:

/// Bytes of one coalesced response: HEADERS plus DATA of a small body.
const CONTENT_BYTES: usize = 1024;

/// The largest MAX_STREAMS frame: the type byte and an 8 byte varint.
const MAX_STREAMS_FRAME_BYTES: usize = 9;

/// The payload bytes header protection needs with the shortest packet number
/// (RFC 9001 5.4.2).
const MIN_SEAL_BYTES: usize = 4;

/// Scratch for a Huffman coded accept-encoding value.
const ACCEPT_ENCODING_SCRATCH: usize = 128;

/// The request :path, Huffman decoded into the connection scratch when coded.
/// A path that does not decode is empty.
fn decodePath(conn: *Connection, req: DecodedRequest) []const u8 {
    if (!req.path_huffman) return req.path;

    const len = huffman.decode(&conn.path_scratch, req.path) orelse return "";

    return conn.path_scratch[0..len];
}

/// The accept-encoding value, Huffman decoded into `scratch` when coded.
fn decodeAcceptEncoding(scratch: []u8, req: DecodedRequest) []const u8 {
    if (!req.accept_encoding_huffman) return req.accept_encoding;

    const len = huffman.decode(scratch, req.accept_encoding) orelse return "";

    return scratch[0..len];
}

/// The highest client bidi stream ID of the pieces, null when none.
fn highestBidiId(pieces: []const StreamPiece) ?u64 {
    var highest: ?u64 = null;
    for (pieces) |piece| {
        if (piece.stream_id % 4 != 0) continue;
        if (highest == null or piece.stream_id > highest.?) highest = piece.stream_id;
    }

    return highest;
}

/// The absolute handler deadline from config.handler_timeout_ms, null for none.
fn handlerDeadline(config: Config) ?u64 {
    if (config.handler_timeout_ms == 0) return null;

    const timeout_ns = @as(u64, config.handler_timeout_ms) * std.time.ns_per_ms;

    return clock.wallClockNs() +| timeout_ns;
}

/// Run the handler on one ready request and queue its response: coalesced when
/// it fits one packet, else registered as a send stream for the pump.
fn serveOne(
    handler: HandlerFn,
    conn: *Connection,
    tx: *SendBatch,
    fd: std.posix.socket_t,
    peer: std.posix.sockaddr.in6,
    pbuf: []u8,
    plen: *usize,
    stream_id: u64,
    decoded: DecodedRequest,
    config: Config,
) void {
    var content: [CONTENT_BYTES]u8 = undefined;
    var ae_scratch: [ACCEPT_ENCODING_SCRATCH]u8 = undefined;
    const req = buildRequest(conn, &ae_scratch, decoded);
    var res: Response = .{};

    const static_slot = handler_mod.invokeHandler(
        handler,
        &req,
        &res,
        stream_id,
        config.io,
        handlerDeadline(config),
        config.public_dir,
    );
    tl_requests_served += 1;
    log.writeAccessRecord(config, &req, &res, conn.peer_addr);

    const built = response.buildRequestStreamContent(
        &content,
        res.status,
        res.content_encoding,
        res.body,
    );
    if (built) |content_len| {
        static.releasePin(static_slot);
        pump.packStreamFrame(conn, tx, fd, peer, pbuf, plen, stream_id, content[0..content_len]);

        return;
    }

    const slot = conn.reserveSendStream(stream_id) orelse {
        static.releasePin(static_slot);
        const five = response.buildRequestStreamContent(&content, 500, .identity, "") orelse
            return;
        pump.packStreamFrame(conn, tx, fd, peer, pbuf, plen, stream_id, content[0..five]);

        return;
    };
    slot.* = .{
        .active = true,
        .stream_id = stream_id,
        .status = res.status,
        .body = res.body,
        .content_encoding = res.content_encoding,
        .content_len = pump.streamContentLen(res.status, res.content_encoding, res.body),
        .stream_limit = conn.client_max_stream_data,
        .static_slot = static_slot,
    };
}

/// Answer 503 to a request the pool had no room to assemble.
fn serveOverloaded(
    conn: *Connection,
    tx: *SendBatch,
    fd: std.posix.socket_t,
    peer: std.posix.sockaddr.in6,
    pbuf: []u8,
    plen: *usize,
    stream_id: u64,
    head: DecodedRequest,
    config: Config,
) void {
    var content: [CONTENT_BYTES]u8 = undefined;
    var ae_scratch: [ACCEPT_ENCODING_SCRATCH]u8 = undefined;
    const len = response.buildRequestStreamContent(&content, 503, .identity, "") orelse return;

    const req = buildRequest(conn, &ae_scratch, head);
    const res: Response = .{
        .status = 503,
    };
    log.writeAccessRecord(config, &req, &res, conn.peer_addr);
    tl_requests_served += 1;

    pump.packStreamFrame(conn, tx, fd, peer, pbuf, plen, stream_id, content[0..len]);
}

// --------------------------------------------------------- //
// Public:

/// Requests served on this worker thread. Plain increment, the worker reports it
/// in its stop line, so a REUSEPORT skew across workers shows.
pub threadlocal var tl_requests_served: u64 = 0;

/// Decide what one request stream frame means: serve a whole request at once,
/// hold an unfinished one in the pool, or refuse it as overloaded.
///
/// Note:
/// - A whole request in one frame is served from the packet, never pooled.
/// - A served pooled request sets `held`, the caller releases it after the
///   response, the request slices point into the slot.
/// - A request past the slot size is served with body_complete false and
///   body_received counting the dropped bytes.
///
/// Param:
/// pool - *reassembly.Pool (the worker's pool)
/// now_us - u64 (monotonic time, for the stale sweep)
/// cid - *const ConnId (the connection)
/// piece - StreamPiece (the frame)
/// held - *?*reassembly.PendingStream (receives the slot to release)
///
/// Return:
/// - Ready (serve, hold, or overloaded)
pub fn takeReadyRequest(
    pool: *reassembly.Pool,
    now_us: u64,
    cid: *const ConnId,
    piece: StreamPiece,
    held: *?*reassembly.PendingStream,
) Ready {
    if (piece.request) |whole| {
        if (whole.body_complete) {
            return .{
                .serve = whole,
            };
        }
    }

    const fed = pool.feed(now_us, cid, piece.stream_id, piece.offset, piece.data, piece.fin);
    switch (fed) {
        .ready => |slot| {
            var decoded = request.decodeAssembledRequest(slot.assembledMutable(), true) orelse {
                pool.release(slot);

                return .{
                    .hold = null,
                };
            };

            if (slot.dropped != 0) {
                decoded.body_received += slot.dropped;
                decoded.body_complete = false;
            }
            held.* = slot;

            return .{
                .serve = decoded,
            };
        },
        .waiting => |slot| return .{
            .hold = slot,
        },
        .refused => {
            const head = piece.request orelse return .{
                .hold = null,
            };

            return .{
                .overloaded = head,
            };
        },
    }
}

/// The handler Request for a decoded request, with the :path and the
/// accept-encoding Huffman decoded.
///
/// Param:
/// conn - *Connection (owns the :path scratch)
/// ae_scratch - []u8 (scratch for accept-encoding)
/// decoded - DecodedRequest (the request)
///
/// Return:
/// - Request (slices point into the packet, the pool, or the scratch)
pub fn buildRequest(conn: *Connection, ae_scratch: []u8, decoded: DecodedRequest) Request {
    return .{
        .method = decoded.method,
        .path = decodePath(conn, decoded),
        .body = decoded.body,
        .body_received = decoded.body_received,
        .body_complete = decoded.body_complete,
        .accept_encoding = decodeAcceptEncoding(ae_scratch, decoded),
    };
}

/// Answer the 1-RTT payload captured on the connection: apply ACKs and credit,
/// run the handler for every ready request, coalesce small responses into one
/// packet, register large ones as send streams, and pump every send stream.
///
/// Note:
/// - A packet carrying no request is still acknowledged, so the client stops
///   retransmitting.
/// - The first packet of a connection carries HANDSHAKE_DONE and the control
///   stream SETTINGS.
///
/// Param:
/// handler - HandlerFn (the application handler)
/// table - *serve.ConnTable (the worker's connections)
/// pool - *reassembly.Pool (the worker's pool)
/// replies - *ReplyPool (the worker's held packet copies)
/// data - []const u8 (the short header datagram, for its DCID)
/// tx - *SendBatch (the worker's send batch)
/// fd - std.posix.socket_t (the bound UDP socket)
/// peer - std.posix.sockaddr.in6 (the client address)
/// config - Config (limits, handler timeout, logger)
///
/// Return:
/// - void
pub fn sendResponse(
    handler: HandlerFn,
    table: *serve.ConnTable,
    pool: *reassembly.Pool,
    replies: *ReplyPool,
    data: []const u8,
    tx: *SendBatch,
    fd: std.posix.socket_t,
    peer: std.posix.sockaddr.in6,
    config: Config,
) void {
    const cid_len: usize = config.cid_len;
    if (data.len < 1 + cid_len) return;

    const dcid = ConnId.fromSlice(data[1 .. 1 + cid_len]);
    const conn = table.find(&dcid) orelse return;
    if (!conn.app_ready) return;

    conn.replies = replies;
    conn.peer_addr = peer;
    conn.last_activity_us = recovery.nowUs();

    const payload = conn.app_payload_buf[0..conn.app_payload_len];
    var pieces: [request.MAX_REQUESTS_PER_PACKET]StreamPiece = undefined;
    const count = request.parseStreamPieces(payload, &pieces);

    var ack_pending: ?u64 = null;
    var max_streams_pending: ?u64 = null;
    var max_data_pending: ?u64 = null;
    const stream_bytes = request.streamBytes(payload);
    if (stream_bytes != 0) {
        max_data_pending = conn.replenishMaxData(stream_bytes, flight.INITIAL_MAX_DATA);
    }

    maintenance.applyAcks(conn, payload);
    pump.resendReplies(conn, tx, fd, peer);

    var pbuf: [pump.COALESCE_PAYLOAD_MAX]u8 = undefined;
    var plen: usize = 0;
    if (conn.ack.have_largest) {
        plen += response.buildAckRanges(
            pbuf[plen..],
            conn.ack.largest_pn,
            conn.ack.received_mask,
        );
    }
    if (!conn.first_response_sent) {
        pbuf[plen] = 0x1e;
        plen += 1;
        _ = response.writeStreamFrame(&pbuf, &plen, 3, false, &.{ 0x00, 0x04, 0x00 });
        conn.first_response_sent = true;
    }
    if (max_data_pending) |granted| {
        plen += response.buildMaxData(pbuf[plen..], granted);
        max_data_pending = null;
    }

    for (pieces[0..count]) |piece| {
        if (conn.findSendStream(piece.stream_id) != null) continue;

        var held: ?*reassembly.PendingStream = null;
        defer if (held) |slot| pool.release(slot);

        switch (takeReadyRequest(pool, conn.last_activity_us, &conn.dcid, piece, &held)) {
            .serve => |decoded| serveOne(
                handler,
                conn,
                tx,
                fd,
                peer,
                &pbuf,
                &plen,
                piece.stream_id,
                decoded,
                config,
            ),
            .hold => |pending| {
                const slot = pending orelse continue;
                const granted =
                    slot.replenishStreamData(flight.INITIAL_MAX_STREAM_DATA) orelse continue;
                plen += response.buildMaxStreamData(pbuf[plen..], piece.stream_id, granted);
            },
            .overloaded => |head| serveOverloaded(
                conn,
                tx,
                fd,
                peer,
                &pbuf,
                &plen,
                piece.stream_id,
                head,
                config,
            ),
        }
    }

    maintenance.applyStreamCredit(conn, payload);

    // After the requests: a stream answered above by now either finished or holds a slot.
    const highest = highestBidiId(pieces[0..count]);
    const window = serve.streamWindow(config);
    const assembling = if (conn.bidiCreditLow(highest, window)) pool.heldBy(&conn.dcid) else 0;
    if (conn.replenishBidiStreams(highest, window, assembling)) |granted| {
        if (pbuf.len - plen < MAX_STREAMS_FRAME_BYTES) {
            pump.sealReply(conn, tx, fd, peer, pbuf[0..plen]);
            // PADDING frames first: a payload under 4 bytes is too short to seal.
            @memset(pbuf[0..MIN_SEAL_BYTES], 0);
            plen = MIN_SEAL_BYTES;
        }
        plen += response.buildMaxStreams(pbuf[plen..], granted);
    }

    if (plen > 0) pump.sealReply(conn, tx, fd, peer, pbuf[0..plen]);

    for (conn.sendStreams()) |*stream| {
        if (!stream.active) continue;

        _ = pump.pumpStream(
            conn,
            stream,
            tx,
            fd,
            peer,
            &ack_pending,
            &max_streams_pending,
            &max_data_pending,
            config,
        );
    }
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const POST_PAYLOAD_HEX = "0b0015" ++ "010f" ++ "0000" ++ "d4" ++ "510a" ++
    "2f626173656c696e6532" ++ "0002" ++ "3230";
const OPEN_GET_PAYLOAD_HEX = "0a0011" ++ "010f" ++ "0000" ++ "d1" ++ "510a" ++
    "2f626173656c696e6532";
const POST_HEAD_PAYLOAD_HEX = "0a0011" ++ "010f" ++ "0000" ++ "d4" ++ "510a" ++
    "2f626173656c696e6532";
const POST_BODY_PAYLOAD_HEX = "0f001104" ++ "0002" ++ "3230";

const TEST_DCID = [_]u8{ 0x83, 0x94, 0xc8, 0xf0, 0x3e, 0x51, 0x57, 0x08 };

const varint = @import("../quic/varint.zig");

fn testHex(comptime text: []const u8) [text.len / 2]u8 {
    var out: [text.len / 2]u8 = undefined;
    _ = std.fmt.hexToBytes(&out, text) catch |err| switch (err) {
        error.InvalidCharacter, error.InvalidLength, error.NoSpaceLeft => @panic("bad hex"),
    };

    return out;
}

fn onlyPiece(payload: []const u8) !StreamPiece {
    var pieces: [2]StreamPiece = undefined;
    if (request.parseStreamPieces(payload, &pieces) != 1) return error.TestUnexpectedResult;

    return pieces[0];
}

fn testPool(streams: usize) !reassembly.Pool {
    return reassembly.Pool.init(std.testing.allocator, streams, reassembly.DEFAULT_STREAM_BYTES);
}

fn testCid(first: u8) ConnId {
    return ConnId.fromSlice(&.{ first, 2, 3, 4, 5, 6, 7, 8 });
}

/// One STREAM frame on stream 0 at `offset`, ending the stream, holding one
/// DATA frame with `body`.
fn testBodyPayload(out: []u8, offset: u64, body: []const u8) []const u8 {
    var pos: usize = 0;
    out[pos] = 0x0f;
    pos += 1;
    pos += varint.write(out[pos..], 0);
    pos += varint.write(out[pos..], offset);
    pos += varint.write(out[pos..], 1 + varint.encodedLen(body.len) + body.len);
    out[pos] = 0x00;
    pos += 1;
    pos += varint.write(out[pos..], body.len);
    @memcpy(out[pos..][0..body.len], body);
    pos += body.len;

    return out[0..pos];
}

/// The head of POST_HEAD_PAYLOAD_HEX fed, then `body_payload`, through `pool`.
fn testJoin(pool: *reassembly.Pool, body_payload: []const u8) !DecodedRequest {
    const head = testHex(POST_HEAD_PAYLOAD_HEX);
    const cid = testCid(0x88);
    var first_held: ?*reassembly.PendingStream = null;
    _ = takeReadyRequest(pool, 1_000, &cid, try onlyPiece(&head), &first_held);

    var held: ?*reassembly.PendingStream = null;
    defer if (held) |slot| pool.release(slot);
    const outcome = takeReadyRequest(pool, 1_100, &cid, try onlyPiece(body_payload), &held);

    return switch (outcome) {
        .serve => |ready| ready,
        else => error.TestUnexpectedResult,
    };
}

/// One past what a default slot holds.
const TEST_BIG_BODY = reassembly.DEFAULT_STREAM_BYTES + 1024;

test "zix http3 serve: respond, takeReadyRequest serves a whole request unheld" {
    const payload = testHex(POST_PAYLOAD_HEX);
    var pool = try testPool(reassembly.DEFAULT_PENDING_STREAMS);
    defer pool.deinit(std.testing.allocator);
    var held: ?*reassembly.PendingStream = null;

    const cid = testCid(0x11);
    const outcome = takeReadyRequest(&pool, 1_000, &cid, try onlyPiece(&payload), &held);
    const decoded = switch (outcome) {
        .serve => |ready| ready,
        else => return error.TestUnexpectedResult,
    };

    try std.testing.expect(held == null);
    try std.testing.expectEqualSlices(u8, "20", decoded.body);
    try std.testing.expect(decoded.body_complete);
}

test "zix http3 serve: respond, takeReadyRequest holds a request until FIN" {
    const head = testHex(POST_HEAD_PAYLOAD_HEX);
    const body = testHex(POST_BODY_PAYLOAD_HEX);
    var pool = try testPool(reassembly.DEFAULT_PENDING_STREAMS);
    defer pool.deinit(std.testing.allocator);
    const cid = testCid(0x22);

    var first_held: ?*reassembly.PendingStream = null;
    switch (takeReadyRequest(&pool, 1_000, &cid, try onlyPiece(&head), &first_held)) {
        .hold => {},
        else => return error.TestUnexpectedResult,
    }
    try std.testing.expect(first_held == null);

    var held: ?*reassembly.PendingStream = null;
    defer if (held) |slot| pool.release(slot);
    const decoded = switch (takeReadyRequest(&pool, 1_100, &cid, try onlyPiece(&body), &held)) {
        .serve => |ready| ready,
        else => return error.TestUnexpectedResult,
    };

    try std.testing.expect(held != null);
    try std.testing.expectEqualSlices(u8, "POST", decoded.method);
    try std.testing.expectEqualSlices(u8, "/baseline2", decoded.path);
    try std.testing.expectEqualSlices(u8, "20", decoded.body);
    try std.testing.expectEqual(@as(u64, 2), decoded.body_received);
    try std.testing.expect(decoded.body_complete);
}

test "zix http3 serve: respond, a held request hands back its slot for credit" {
    const head = testHex(POST_HEAD_PAYLOAD_HEX);
    var pool = try testPool(reassembly.DEFAULT_PENDING_STREAMS);
    defer pool.deinit(std.testing.allocator);
    var held: ?*reassembly.PendingStream = null;

    const cid = testCid(0x77);
    const outcome = takeReadyRequest(&pool, 1_000, &cid, try onlyPiece(&head), &held);
    const pending = switch (outcome) {
        .hold => |slot| slot,
        else => return error.TestUnexpectedResult,
    };
    const slot = pending orelse return error.TestUnexpectedResult;

    try std.testing.expectEqual(@as(u64, head.len - 3), slot.reached);
    try std.testing.expect(slot.replenishStreamData(16).? > slot.reached);
}

test "zix http3 serve: respond, a refused head is overloaded" {
    const head = testHex(POST_HEAD_PAYLOAD_HEX);
    var pool = try testPool(0);
    defer pool.deinit(std.testing.allocator);
    var held: ?*reassembly.PendingStream = null;

    switch (takeReadyRequest(&pool, 1_000, &testCid(0x33), try onlyPiece(&head), &held)) {
        .overloaded => |refused| try std.testing.expectEqualSlices(u8, "POST", refused.method),
        else => return error.TestUnexpectedResult,
    }
    try std.testing.expect(held == null);
}

test "zix http3 serve: respond, a refused frame without a head is dropped" {
    const body = testHex(POST_BODY_PAYLOAD_HEX);
    var pool = try testPool(0);
    defer pool.deinit(std.testing.allocator);
    var held: ?*reassembly.PendingStream = null;

    switch (takeReadyRequest(&pool, 1_000, &testCid(0x44), try onlyPiece(&body), &held)) {
        .hold => |slot| try std.testing.expect(slot == null),
        else => return error.TestUnexpectedResult,
    }
}

test "zix http3 serve: respond, a whole request is served without a pool slot" {
    const payload = testHex(POST_PAYLOAD_HEX);
    var pool = try testPool(0);
    defer pool.deinit(std.testing.allocator);
    var held: ?*reassembly.PendingStream = null;

    const cid = testCid(0x55);
    const outcome = takeReadyRequest(&pool, 1_000, &cid, try onlyPiece(&payload), &held);
    const decoded = switch (outcome) {
        .serve => |ready| ready,
        else => return error.TestUnexpectedResult,
    };

    try std.testing.expect(held == null);
    try std.testing.expect(decoded.body_complete);
}

test "zix http3 serve: respond, a raised stream size serves the body whole" {
    const head = testHex(POST_HEAD_PAYLOAD_HEX);
    const body = testHex(POST_BODY_PAYLOAD_HEX);
    var pool = try reassembly.Pool.init(std.testing.allocator, 1, 64 * 1024);
    defer pool.deinit(std.testing.allocator);
    const cid = testCid(0x66);

    var first_held: ?*reassembly.PendingStream = null;
    _ = takeReadyRequest(&pool, 1_000, &cid, try onlyPiece(&head), &first_held);

    var held: ?*reassembly.PendingStream = null;
    defer if (held) |slot| pool.release(slot);
    const decoded = switch (takeReadyRequest(&pool, 1_100, &cid, try onlyPiece(&body), &held)) {
        .serve => |ready| ready,
        else => return error.TestUnexpectedResult,
    };

    try std.testing.expectEqualSlices(u8, "20", decoded.body);
    try std.testing.expect(decoded.body_complete);
}

test "zix http3 serve: respond, buildRequest hands over the body and its counts" {
    var conn = Connection.init(&TEST_DCID, 1200, 10);
    const payload = testHex(POST_PAYLOAD_HEX);
    var reqs: [2]request.StreamRequest = undefined;
    try std.testing.expectEqual(@as(usize, 1), request.parseRequests(&payload, &reqs));
    var ae_scratch: [ACCEPT_ENCODING_SCRATCH]u8 = undefined;

    const req = buildRequest(&conn, &ae_scratch, reqs[0].request);

    try std.testing.expectEqualSlices(u8, "POST", req.method);
    try std.testing.expectEqualSlices(u8, "/baseline2", req.path);
    try std.testing.expectEqualSlices(u8, "20", req.body);
    try std.testing.expectEqual(@as(u64, 2), req.bodyReceived());
    try std.testing.expect(req.bodyComplete());
    try std.testing.expect(req.body.ptr == payload[22..].ptr);
}

test "zix http3 serve: respond, a bodyless request without FIN is incomplete" {
    var conn = Connection.init(&TEST_DCID, 1200, 10);
    const payload = testHex(OPEN_GET_PAYLOAD_HEX);
    var reqs: [2]request.StreamRequest = undefined;
    try std.testing.expectEqual(@as(usize, 1), request.parseRequests(&payload, &reqs));
    var ae_scratch: [ACCEPT_ENCODING_SCRATCH]u8 = undefined;

    const req = buildRequest(&conn, &ae_scratch, reqs[0].request);

    try std.testing.expectEqual(@as(usize, 0), req.body.len);
    try std.testing.expectEqual(@as(u64, 0), req.bodyReceived());
    try std.testing.expect(!req.bodyComplete());
}

test "zix http3 serve: respond, a bad Huffman path decodes to empty" {
    var conn = Connection.init(&TEST_DCID, 1200, 10);
    const decoded: DecodedRequest = .{
        .method = "GET",
        .path = &.{ 0xff, 0xff, 0xff, 0xff },
        .path_huffman = true,
    };

    try std.testing.expectEqualStrings("", decodePath(&conn, decoded));
}

test "zix http3 serve: respond, highestBidiId skips unidirectional streams" {
    var pieces: [3]StreamPiece = undefined;
    for (&pieces, [_]u64{ 4, 2, 8 }) |*piece, id| {
        piece.* = .{
            .stream_id = id,
            .offset = 0,
            .fin = true,
            .data = "",
            .request = null,
        };
    }

    try std.testing.expectEqual(@as(u64, 8), highestBidiId(&pieces).?);
    try std.testing.expect(highestBidiId(pieces[1..2]) == null);
}

test "zix http3 serve: respond, handlerDeadline is null without a timeout" {
    var config: Config = .{
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        .ip = "127.0.0.1",
        .port = 0,
        .dispatch_model = .ASYNC,
    };
    try std.testing.expect(handlerDeadline(config) == null);

    config.handler_timeout_ms = 1000;
    try std.testing.expect(handlerDeadline(config).? > clock.wallClockNs());
}

test "zix http3 serve: respond, a body past the slot is served short and cut" {
    var pool = try testPool(reassembly.DEFAULT_PENDING_STREAMS);
    defer pool.deinit(std.testing.allocator);
    const body: [TEST_BIG_BODY]u8 = @splat('y');
    var buf: [TEST_BIG_BODY + 64]u8 = undefined;

    const decoded = try testJoin(&pool, testBodyPayload(&buf, 17, &body));

    try std.testing.expect(decoded.body.len < body.len);
    try std.testing.expect(decoded.body_received >= body.len);
    try std.testing.expect(!decoded.body_complete);
    try std.testing.expectEqualSlices(u8, body[0..decoded.body.len], decoded.body);
}

test "zix http3 serve: respond, a slot sized past the body serves it whole" {
    var pool = try reassembly.Pool.init(std.testing.allocator, 1, TEST_BIG_BODY * 2);
    defer pool.deinit(std.testing.allocator);
    const body: [TEST_BIG_BODY]u8 = @splat('y');
    var buf: [TEST_BIG_BODY + 64]u8 = undefined;

    const decoded = try testJoin(&pool, testBodyPayload(&buf, 17, &body));

    try std.testing.expectEqualSlices(u8, &body, decoded.body);
    try std.testing.expectEqual(@as(u64, body.len), decoded.body_received);
    try std.testing.expect(decoded.body_complete);
}

