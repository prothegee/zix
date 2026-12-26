//! ZIX Http3 serve pump
//!
//! ### file: src/zix/udp/http3/serve/pump.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The 1-RTT send side: seal a payload into the send batch, pump a large
//! response stream within flow control and the congestion window, and pack
//! small responses into one packet.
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
const ContentEncoding = @import("../content_encoding.zig").ContentEncoding;
const Connection = @import("../quic/Connection.zig");
const SendStream = @import("../quic/SendStream.zig");
const SentRangeInfo = @import("../quic/SentRangeInfo.zig");
const SendBatch = @import("../../datagram/SendBatch.zig");
const log = @import("../log.zig");
const protection = @import("../quic/protection.zig");
const recovery = @import("../quic/recovery.zig");
const request = @import("../h3/request.zig");
const response = @import("../h3/response.zig");
const varint = @import("../quic/varint.zig");

// --------------------------------------------------------- //
// Private:

/// Bytes kept back in a datagram for the short header, the STREAM frame
/// header, the AEAD tag, and the control frames the first packet carries.
const PER_PACKET_FRAME_RESERVE: usize = 160;

/// Take a pending value, so only one packet of a call carries it.
fn take(pending: *?u64) ?u64 {
    const value = pending.*;
    pending.* = null;

    return value;
}

/// The in-flight ceiling in bytes: config.max_inflight_packets, clamped to the
/// sent-range ring, times the datagram size.
fn windowCap(config: Config) u64 {
    const packets: u64 = @min(config.max_inflight_packets, Connection.MAX_SENT_RANGES);

    return packets *| config.max_datagram_size;
}

/// Whether the client must acknowledge the payload (RFC 9000 13.2): it carries
/// a frame besides the leading ACK. An ACK alone is never tracked, nothing would
/// ever retire it.
fn ackEliciting(payload: []const u8) bool {
    if (payload.len == 0) return false;
    if (payload[0] != 0x02 and payload[0] != 0x03) return true;

    const ack_len = request.skipFrame(payload) orelse return false;

    return ack_len < payload.len;
}

/// Seal a 1-RTT payload into a short packet straight in the send batch slot,
/// flushing first when the batch has no room.
///
/// Return:
/// - ?u32 (the packet number, null when nothing was queued)
fn seal(
    conn: *Connection,
    tx: *SendBatch,
    fd: std.posix.socket_t,
    peer: std.posix.sockaddr.in6,
    payload: []const u8,
) ?u32 {
    if (conn.app_pn == std.math.maxInt(u32)) return null;

    const needed = payload.len + protection.SHORT_SEAL_OVERHEAD_MAX;
    const slot = tx.reserve(needed) orelse blk: {
        tx.flush(fd) catch |err| switch (err) {
            // Best effort: the batch stays queued for the loop's next flush.
            error.ZixUdp_SendBatch_SendFailed,
            error.ZixUdp_SendBatch_OutOfMemory,
            => return null,
        };
        break :blk tx.reserve(needed) orelse return null;
    };

    const sealed = protection.sealShort(
        slot,
        conn.app_keys.server,
        conn.peer_scid.slice(),
        conn.app_pn,
        payload,
    );
    const reply = sealed catch |err| switch (err) {
        // A payload past the slot is dropped, nothing partial goes out.
        else => return null,
    };
    const packet_number = conn.app_pn;
    conn.app_pn += 1;

    tx.commit(peer, reply.len);

    return packet_number;
}

// --------------------------------------------------------- //
// Public:

/// The largest 1-RTT datagram the response path emits. It bounds the pump's
/// scratch and the send batch slot, so the runtime datagram size never outgrows
/// them.
pub const MAX_SEND_DATAGRAM_SIZE: usize = 16 * 1024;

/// One coalesced response packet's payload budget, under 1200 bytes once the
/// short header and the AEAD tag are added.
pub const COALESCE_PAYLOAD_MAX: usize = 1100;

/// The stream offset the pump may reach this round: the flow control ceiling,
/// capped so the connection never holds more than a congestion window (RFC 9002
/// 7) or `window_cap` in flight.
///
/// Param:
/// fc_limit - usize (the flow control reachable offset)
/// sent - usize (the offset already sent)
/// congestion_window - u64 (conn.cc.congestion_window)
/// bytes_in_flight - u64 (conn.bytes_in_flight)
/// window_cap - u64 (the in-flight ceiling in bytes)
///
/// Return:
/// - usize (the offset to send up to, never below `sent` unless fc_limit is)
pub fn pumpLimit(
    fc_limit: usize,
    sent: usize,
    congestion_window: u64,
    bytes_in_flight: u64,
    window_cap: u64,
) usize {
    const window = @min(congestion_window, window_cap);
    const room = window -| bytes_in_flight;
    const room_bytes: usize = std.math.cast(usize, room) orelse std.math.maxInt(usize);

    return @min(fc_limit, sent +| room_bytes);
}

/// Copy `dst.len` bytes of the response stream (the HTTP/3 prefix, then the
/// body) from stream offset `off`, without joining prefix and body.
///
/// Param:
/// prefix - []const u8 (HEADERS plus the DATA frame header)
/// body - []const u8 (the body)
/// off - usize (stream offset, off + dst.len within prefix plus body)
/// dst - []u8 (the destination)
///
/// Return:
/// - void
pub fn copyStreamSlice(prefix: []const u8, body: []const u8, off: usize, dst: []u8) void {
    var written: usize = 0;
    var pos = off;

    if (pos < prefix.len) {
        const count = @min(dst.len, prefix.len - pos);
        @memcpy(dst[0..count], prefix[pos..][0..count]);
        written += count;
        pos += count;
    }

    if (written < dst.len) {
        const body_pos = pos - prefix.len;
        @memcpy(dst[written..], body[body_pos..][0 .. dst.len - written]);
    }
}

/// The response stream length: the prefix (HEADERS plus DATA header) plus the
/// body. The coding is part of the prefix.
///
/// Param:
/// status - u16 (the HTTP status)
/// content_encoding - ContentEncoding (the body coding)
/// body - []const u8 (the body)
///
/// Return:
/// - usize (the stream length)
pub fn streamContentLen(status: u16, content_encoding: ContentEncoding, body: []const u8) usize {
    var buf: [32]u8 = undefined;
    const built = response.buildStreamPrefix(&buf, status, content_encoding, body.len);
    const prefix_len = built orelse 0;

    return prefix_len + body.len;
}

/// Seal a 1-RTT payload into a short packet straight in the send batch slot,
/// flushing first when the batch has no room.
///
/// Note:
/// - Committed only after a good seal, so a failure consumes no packet number.
/// - A connection whose packet number reached the u32 max sends nothing more:
///   a wrapped number would reuse an AEAD nonce.
///
/// Param:
/// conn - *Connection (keys, packet number, sent-range log)
/// tx - *SendBatch (the worker's send batch)
/// fd - std.posix.socket_t (flushed on when the batch is full)
/// peer - std.posix.sockaddr.in6 (the destination)
/// payload - []const u8 (the frames)
/// retransmit - ?SentRangeInfo (the stream range carried, for loss detection)
///
/// Return:
/// - void
pub fn sealAndQueue(
    conn: *Connection,
    tx: *SendBatch,
    fd: std.posix.socket_t,
    peer: std.posix.sockaddr.in6,
    payload: []const u8,
    retransmit: ?SentRangeInfo,
) void {
    const packet_number = seal(conn, tx, fd, peer, payload) orelse return;

    if (retransmit) |info| conn.recordSentRange(packet_number, recovery.nowUs(), info);
}

/// Seal a coalesced packet (small responses, credit, SETTINGS) and hold a copy
/// until the client acknowledges it.
///
/// Note:
/// - A packet carrying only an ACK is not tracked.
/// - Best effort without a free ring slot or a free copy: the packet still goes
///   out, but a loss of it is not repaired.
///
/// Param:
/// conn - *Connection (keys, packet number, held copies)
/// tx - *SendBatch (the worker's send batch)
/// fd - std.posix.socket_t (flushed on when the batch is full)
/// peer - std.posix.sockaddr.in6 (the destination)
/// payload - []const u8 (the frames)
///
/// Return:
/// - void
pub fn sealReply(
    conn: *Connection,
    tx: *SendBatch,
    fd: std.posix.socket_t,
    peer: std.posix.sockaddr.in6,
    payload: []const u8,
) void {
    const packet_number = seal(conn, tx, fd, peer, payload) orelse return;

    const pool = conn.replies orelse return;
    if (!ackEliciting(payload) or !conn.hasRangeRoom()) return;

    const slot = pool.hold(payload) orelse return;
    const entry = &conn.sent_ranges[conn.sent_ranges_cursor % Connection.MAX_SENT_RANGES];
    conn.recordReply(entry, packet_number, recovery.nowUs(), slot, @intCast(payload.len));
    conn.sent_ranges_cursor +%= 1;
}

/// Send every coalesced packet declared lost again, each under a new packet
/// number (RFC 9000 13.3).
///
/// Param:
/// conn - *Connection (the connection)
/// tx - *SendBatch (the worker's send batch)
/// fd - std.posix.socket_t (flushed on when the batch is full)
/// peer - std.posix.sockaddr.in6 (the destination)
///
/// Return:
/// - void
pub fn resendReplies(
    conn: *Connection,
    tx: *SendBatch,
    fd: std.posix.socket_t,
    peer: std.posix.sockaddr.in6,
) void {
    const pool = conn.replies orelse return;

    for (&conn.sent_ranges) |*entry| {
        if (!entry.lost) continue;

        const slot = entry.reply_slot orelse continue;
        const payload = pool.get(slot);
        const packet_number = seal(conn, tx, fd, peer, payload) orelse return;
        conn.recordReply(entry, packet_number, recovery.nowUs(), slot, @intCast(payload.len));
    }
}

/// Send as much of a large response stream as flow control and the congestion
/// window allow, as STREAM frames across 1-RTT packets (RFC 9000 19.8).
///
/// Note:
/// - The first response packet of a connection carries HANDSHAKE_DONE and the
///   control stream SETTINGS. The first packet of a call carries the pending
///   ACK, MAX_STREAMS, and MAX_DATA.
/// - Flow control is charged against high_water, so a retransmission is not
///   charged twice (RFC 9000 4.1).
/// - A full sent-range ring stops the pump until an ACK frees a slot, an
///   untracked range could not be resent.
/// - A fully sent stream stays active until onAckFrame retires it.
///
/// Param:
/// conn - *Connection (the connection)
/// stream - *SendStream (the stream to pump)
/// tx - *SendBatch (the worker's send batch)
/// fd - std.posix.socket_t (flushed on when the batch is full)
/// peer - std.posix.sockaddr.in6 (the destination)
/// ack_pending - *?u64 (an ACK to carry, consumed)
/// max_streams_pending - *?u64 (a MAX_STREAMS to carry, consumed)
/// max_data_pending - *?u64 (a MAX_DATA to carry, consumed)
/// config - Config (datagram size, window, logger)
///
/// Return:
/// - bool (true when a packet went out)
pub fn pumpStream(
    conn: *Connection,
    stream: *SendStream,
    tx: *SendBatch,
    fd: std.posix.socket_t,
    peer: std.posix.sockaddr.in6,
    ack_pending: *?u64,
    max_streams_pending: *?u64,
    max_data_pending: *?u64,
    config: Config,
) bool {
    var prefix_buf: [32]u8 = undefined;
    const prefix_len = response.buildStreamPrefix(
        &prefix_buf,
        stream.status,
        stream.content_encoding,
        stream.body.len,
    ) orelse {
        stream.active = false;

        return false;
    };
    const prefix = prefix_buf[0..prefix_len];

    const conn_remaining = conn.client_max_data -| conn.conn_data_sent;
    const remaining: usize = std.math.cast(usize, conn_remaining) orelse std.math.maxInt(usize);
    const stream_limit: usize = std.math.cast(usize, stream.stream_limit) orelse
        std.math.maxInt(usize);
    const credit = @min(stream_limit, stream.high_water +| remaining);
    const fc_limit = @min(stream.content_len, credit);
    const limit = pumpLimit(
        fc_limit,
        stream.sent,
        conn.cc.congestion_window,
        conn.bytes_in_flight,
        windowCap(config),
    );
    if (limit <= stream.sent) return false;

    const dgram: usize = @intCast(conn.sendDatagramSize(
        config.max_datagram_size,
        MAX_SEND_DATAGRAM_SIZE,
    ));
    var chunk_budget = dgram - PER_PACKET_FRAME_RESERVE;
    if (config.max_stream_chunk != 0) chunk_budget = @min(chunk_budget, config.max_stream_chunk);

    var payload: [MAX_SEND_DATAGRAM_SIZE]u8 = undefined;
    var sent_any = false;
    while (stream.sent < limit and conn.hasRangeRoom()) {
        const chunk = @min(chunk_budget, limit - stream.sent);
        const is_last = stream.sent + chunk == stream.content_len;
        var pos: usize = 0;

        if (!conn.first_response_sent) {
            payload[pos] = 0x1e;
            pos += 1;
            payload[pos] = 0x0a;
            pos += 1;
            pos += varint.write(payload[pos..], 3);
            pos += varint.write(payload[pos..], 3);
            payload[pos] = 0x00;
            payload[pos + 1] = 0x04;
            payload[pos + 2] = 0x00;
            pos += 3;
            conn.first_response_sent = true;
        }

        if (take(ack_pending)) |largest| pos += response.buildAck(payload[pos..], largest);
        if (take(max_streams_pending)) |granted| {
            pos += response.buildMaxStreams(payload[pos..], granted);
        }
        if (take(max_data_pending)) |granted| {
            pos += response.buildMaxData(payload[pos..], granted);
        }

        payload[pos] = 0x0e | @as(u8, if (is_last) 0x01 else 0x00);
        pos += 1;
        pos += varint.write(payload[pos..], stream.stream_id);
        pos += varint.write(payload[pos..], stream.sent);
        pos += varint.write(payload[pos..], chunk);
        copyStreamSlice(prefix, stream.body, stream.sent, payload[pos..][0..chunk]);
        pos += chunk;

        sealAndQueue(conn, tx, fd, peer, payload[0..pos], .{
            .stream_id = stream.stream_id,
            .offset = stream.sent,
            .length = @intCast(chunk),
        });

        const offset_after = stream.sent + chunk;
        if (offset_after > stream.high_water) {
            conn.conn_data_sent += offset_after - stream.high_water;
            stream.high_water = offset_after;
        }
        stream.sent = offset_after;
        stream.unacked += chunk;
        sent_any = true;
    }

    if (stream.complete()) {
        log.logSystem(
            config,
            .INFO,
            "stream {d} fully sent ({d} bytes), awaiting ack",
            .{
                stream.stream_id,
                stream.content_len,
            },
        );
    }

    return sent_any;
}

/// Append a response STREAM frame with FIN to the coalesced packet, sealing the
/// packet and starting a fresh one when the frame does not fit.
///
/// Note:
/// - A response content is at most 1024 bytes, so it always fits an empty
///   packet and the retry cannot loop.
///
/// Param:
/// conn - *Connection (keys for the seal)
/// tx - *SendBatch (the worker's send batch)
/// fd - std.posix.socket_t (flushed on when the batch is full)
/// peer - std.posix.sockaddr.in6 (the destination)
/// pbuf - []u8 (the coalesced payload)
/// plen - *usize (bytes of pbuf in use)
/// stream_id - u64 (the request stream)
/// content - []const u8 (HEADERS plus DATA)
///
/// Return:
/// - void
pub fn packStreamFrame(
    conn: *Connection,
    tx: *SendBatch,
    fd: std.posix.socket_t,
    peer: std.posix.sockaddr.in6,
    pbuf: []u8,
    plen: *usize,
    stream_id: u64,
    content: []const u8,
) void {
    if (response.writeStreamFrame(pbuf, plen, stream_id, true, content)) return;

    sealReply(conn, tx, fd, peer, pbuf[0..plen.*]);
    plen.* = 0;
    _ = response.writeStreamFrame(pbuf, plen, stream_id, true, content);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const keyschedule = @import("../quic/keyschedule.zig");
const ConnId = @import("../quic/ConnId.zig");
const ReplyPool = @import("../quic/ReplyPool.zig");

const TEST_DCID = [_]u8{ 0x83, 0x94, 0xc8, 0xf0, 0x3e, 0x51, 0x57, 0x08 };

/// A connection with 1-RTT keys and a large flow control credit.
fn testConn() Connection {
    var conn = Connection.init(&TEST_DCID, 1200, 10);
    const zero: [32]u8 = @splat(0);
    conn.app_keys = keyschedule.applicationKeys(zero, zero);
    conn.app_ready = true;
    conn.peer_scid = ConnId.fromSlice(&.{ 1, 2, 3, 4 });
    conn.client_max_data = 1 << 30;

    return conn;
}

fn testConfig() Config {
    return .{
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        .ip = "127.0.0.1",
        .port = 0,
        .dispatch_model = .ASYNC,
    };
}

fn testBatch() !SendBatch {
    return SendBatch.init(std.testing.allocator, 32, 32 * 1300);
}

const TEST_PEER = std.mem.zeroes(std.posix.sockaddr.in6);

const TEST_FD: std.posix.socket_t = if (@import("builtin").target.os.tag == .windows)
    std.os.windows.INVALID_HANDLE_VALUE
else
    -1;

test "zix http3 serve: pump, copyStreamSlice spans prefix and body" {
    var dst: [6]u8 = undefined;
    copyStreamSlice("PRE", "0123456789", 1, &dst);
    try std.testing.expectEqualStrings("RE0123", &dst);

    var inside: [4]u8 = undefined;
    copyStreamSlice("PRE", "0123456789", 5, &inside);
    try std.testing.expectEqualStrings("2345", &inside);
}

test "zix http3 serve: pump, copyStreamSlice of the prefix only" {
    var dst: [2]u8 = undefined;
    copyStreamSlice("PRE", "body", 0, &dst);

    try std.testing.expectEqualStrings("PR", &dst);
}

test "zix http3 serve: pump, pumpLimit caps at window, cap, and flow control" {
    const cap = 153_600;

    try std.testing.expectEqual(@as(usize, 12_000), pumpLimit(1_000_000, 0, 12_000, 0, cap));
    try std.testing.expectEqual(@as(usize, 5_000), pumpLimit(5_000, 0, 12_000, 0, cap));
    try std.testing.expectEqual(@as(usize, 153_600), pumpLimit(1_000_000, 0, 1_000_000, 0, cap));
    const full = pumpLimit(1_000_000, 3_000, 12_000, 12_000, cap);
    try std.testing.expectEqual(@as(usize, 3_000), full);

    const partial = pumpLimit(1_000_000, 3_000, 12_000, 4_000, cap);
    try std.testing.expectEqual(@as(usize, 11_000), partial);
}

test "zix http3 serve: pump, pumpLimit with more in flight than the window adds nothing" {
    try std.testing.expectEqual(@as(usize, 100), pumpLimit(1_000, 100, 1_000, 5_000, 2_000));
}

test "zix http3 serve: pump, streamContentLen adds the prefix" {
    const len = streamContentLen(200, .identity, "hello");

    try std.testing.expectEqual(@as(usize, 5 + 5 + 2), len);
}

test "zix http3 serve: pump, windowCap saturates a huge datagram size" {
    var config = testConfig();
    config.max_datagram_size = std.math.maxInt(u64);

    try std.testing.expectEqual(std.math.maxInt(u64), windowCap(config));
}

test "zix http3 serve: pump, sealAndQueue queues one packet and records the range" {
    var conn = testConn();
    var tx = try testBatch();
    defer tx.deinit();

    sealAndQueue(&conn, &tx, TEST_FD, TEST_PEER, "abc", .{
        .stream_id = 4,
        .offset = 0,
        .length = 3,
    });

    try std.testing.expectEqual(@as(usize, 1), tx.count);
    try std.testing.expectEqual(@as(u32, 1), conn.app_pn);
    try std.testing.expectEqual(@as(u64, 3), conn.bytes_in_flight);
}

test "zix http3 serve: pump, sealAndQueue at the last packet number sends nothing" {
    var conn = testConn();
    conn.app_pn = std.math.maxInt(u32);
    var tx = try testBatch();
    defer tx.deinit();

    sealAndQueue(&conn, &tx, TEST_FD, TEST_PEER, "abc", null);

    try std.testing.expectEqual(@as(usize, 0), tx.count);
    try std.testing.expectEqual(std.math.maxInt(u32), conn.app_pn);
}

test "zix http3 serve: pump, a full ring stops the pump before a range is lost" {
    var conn = testConn();
    conn.cc.congestion_window = 1 << 30;
    var tx = try testBatch();
    defer tx.deinit();

    const body: [200 * 1024]u8 = @splat('b');
    const stream = conn.reserveSendStream(0).?;
    stream.* = .{
        .active = true,
        .stream_id = 0,
        .body = &body,
        .content_len = streamContentLen(200, .identity, &body),
        .stream_limit = 1 << 20,
    };
    for (conn.sent_ranges[2..]) |*entry| entry.in_flight = true;
    var ack: ?u64 = null;
    var streams: ?u64 = null;
    var data: ?u64 = null;

    _ = pumpStream(
        &conn,
        stream,
        &tx,
        TEST_FD,
        TEST_PEER,
        &ack,
        &streams,
        &data,
        testConfig(),
    );

    try std.testing.expectEqual(@as(usize, 2), tx.count);
    try std.testing.expectEqual(stream.sent, stream.unacked);
}

test "zix http3 serve: pump, a lost reply goes out again under a new number" {
    var pool = try ReplyPool.init(std.testing.allocator, 4, COALESCE_PAYLOAD_MAX);
    defer pool.deinit(std.testing.allocator);
    var conn = testConn();
    conn.replies = &pool;
    var tx = try testBatch();
    defer tx.deinit();

    sealReply(&conn, &tx, TEST_FD, TEST_PEER, "\x1e\x00\x00\x00");
    try std.testing.expect(conn.sent_ranges[0].in_flight);

    conn.sent_ranges[0].in_flight = false;
    conn.sent_ranges[0].lost = true;
    resendReplies(&conn, &tx, TEST_FD, TEST_PEER);

    try std.testing.expectEqual(@as(usize, 2), tx.count);
    try std.testing.expectEqual(@as(u64, 1), conn.sent_ranges[0].packet_number);
    try std.testing.expect(conn.sent_ranges[0].in_flight);
    try std.testing.expect(!conn.sent_ranges[0].lost);
    try std.testing.expectEqual(@as(usize, 3), pool.free_count);
}

test "zix http3 serve: pump, an ACK only packet is not tracked" {
    var pool = try ReplyPool.init(std.testing.allocator, 4, COALESCE_PAYLOAD_MAX);
    defer pool.deinit(std.testing.allocator);
    var conn = testConn();
    conn.replies = &pool;
    var tx = try testBatch();
    defer tx.deinit();

    sealReply(&conn, &tx, TEST_FD, TEST_PEER, &.{ 0x02, 0x05, 0x00, 0x00, 0x00 });

    try std.testing.expectEqual(@as(usize, 1), tx.count);
    try std.testing.expectEqual(@as(usize, 4), pool.free_count);
}

test "zix http3 serve: pump, a reply without a free copy still goes out" {
    var pool = try ReplyPool.init(std.testing.allocator, 0, COALESCE_PAYLOAD_MAX);
    defer pool.deinit(std.testing.allocator);
    var conn = testConn();
    conn.replies = &pool;
    var tx = try testBatch();
    defer tx.deinit();

    sealReply(&conn, &tx, TEST_FD, TEST_PEER, "\x1e\x00\x00\x00");

    try std.testing.expectEqual(@as(usize, 1), tx.count);
    try std.testing.expectEqual(@as(u64, 0), conn.bytes_in_flight);
}

test "zix http3 serve: pump, pumpStream sends a body across packets" {
    var conn = testConn();
    var tx = try testBatch();
    defer tx.deinit();

    const body: [3000]u8 = @splat('b');
    const stream = conn.reserveSendStream(0).?;
    stream.* = .{
        .active = true,
        .stream_id = 0,
        .body = &body,
        .content_len = streamContentLen(200, .identity, &body),
        .stream_limit = 1 << 20,
    };
    var ack: ?u64 = 5;
    var streams: ?u64 = null;
    var data: ?u64 = null;

    const sent = pumpStream(
        &conn,
        stream,
        &tx,
        TEST_FD,
        TEST_PEER,
        &ack,
        &streams,
        &data,
        testConfig(),
    );
    try std.testing.expect(sent);
    try std.testing.expect(stream.complete());
    try std.testing.expect(tx.count >= 3);
    try std.testing.expect(ack == null);
    try std.testing.expect(conn.first_response_sent);
    try std.testing.expectEqual(@as(u64, stream.content_len), conn.conn_data_sent);
    try std.testing.expectEqual(stream.content_len, stream.unacked);
}

test "zix http3 serve: pump, pumpStream stops at the stream credit" {
    var conn = testConn();
    var tx = try testBatch();
    defer tx.deinit();

    const body: [3000]u8 = @splat('b');
    const stream = conn.reserveSendStream(0).?;
    stream.* = .{
        .active = true,
        .stream_id = 0,
        .body = &body,
        .content_len = streamContentLen(200, .identity, &body),
        .stream_limit = 500,
    };
    var ack: ?u64 = null;
    var streams: ?u64 = null;
    var data: ?u64 = null;

    _ = pumpStream(
        &conn,
        stream,
        &tx,
        TEST_FD,
        TEST_PEER,
        &ack,
        &streams,
        &data,
        testConfig(),
    );
    try std.testing.expectEqual(@as(usize, 500), stream.sent);

    const again = pumpStream(
        &conn,
        stream,
        &tx,
        TEST_FD,
        TEST_PEER,
        &ack,
        &streams,
        &data,
        testConfig(),
    );
    try std.testing.expect(!again);
}

test "zix http3 serve: pump, pumpStream without credit sends nothing" {
    var conn = testConn();
    conn.client_max_data = 0;
    var tx = try testBatch();
    defer tx.deinit();

    const stream = conn.reserveSendStream(0).?;
    stream.* = .{
        .active = true,
        .stream_id = 0,
        .body = "body",
        .content_len = streamContentLen(200, .identity, "body"),
        .stream_limit = 1 << 20,
    };
    var ack: ?u64 = null;
    var streams: ?u64 = null;
    var data: ?u64 = null;

    const sent = pumpStream(
        &conn,
        stream,
        &tx,
        TEST_FD,
        TEST_PEER,
        &ack,
        &streams,
        &data,
        testConfig(),
    );
    try std.testing.expect(!sent);
    try std.testing.expectEqual(@as(usize, 0), tx.count);
}

test "zix http3 serve: pump, packStreamFrame seals a full packet and starts over" {
    var conn = testConn();
    var tx = try testBatch();
    defer tx.deinit();

    var pbuf: [COALESCE_PAYLOAD_MAX]u8 = undefined;
    var plen: usize = 0;
    const content: [1000]u8 = @splat('c');

    packStreamFrame(&conn, &tx, TEST_FD, TEST_PEER, &pbuf, &plen, 0, &content);
    try std.testing.expectEqual(@as(usize, 0), tx.count);

    packStreamFrame(&conn, &tx, TEST_FD, TEST_PEER, &pbuf, &plen, 4, &content);
    try std.testing.expectEqual(@as(usize, 1), tx.count);
    try std.testing.expect(plen > content.len);
}

