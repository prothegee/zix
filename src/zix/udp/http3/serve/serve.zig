//! ZIX Http3 serve
//!
//! ### file: src/zix/udp/http3/serve/serve.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One datagram through the engine, shared by every dispatch model: demux it to
//! its connection, open it, and run the handshake or the response step.
//!
//! ### note:
//!
//! The connection table is heap allocated by the caller, a ConnTable holds
//! MAX_CONNECTIONS Connections inline.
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
const Config = @import("../Config.zig");
const ConnId = @import("../quic/ConnId.zig");
const Connection = @import("../quic/Connection.zig");
const Datagram = @import("../../datagram/Datagram.zig");
const Event = @import("event.zig").Event;
const ReplyPool = @import("../quic/ReplyPool.zig");
const SendBatch = @import("../../datagram/SendBatch.zig");
const Space = @import("../quic/space.zig").Space;
const close = @import("../quic/close.zig");
const demux = @import("../quic/demux.zig");
const flow = @import("../quic/flow.zig");
const frame = @import("../quic/frame.zig");
const handler_mod = @import("../handler.zig");
const handshake = @import("handshake.zig");
const log = @import("../log.zig");
const packet = @import("../quic/packet.zig");
const protection = @import("../quic/protection.zig");
const pump = @import("pump.zig");
const reassembly = @import("../h3/reassembly/reassembly.zig");
const recovery = @import("../quic/recovery.zig");
const respond = @import("respond.zig");

const HandlerFn = handler_mod.HandlerFn;

// --------------------------------------------------------- //
// Private:

/// Plaintext scratch of one opened packet.
const OPEN_BUF_BYTES: usize = 2048;

/// Open a client Initial, feed its CRYPTO frames, and report whether a complete
/// ClientHello is there.
fn openClientInitial(conn: *Connection, data: []const u8) Event {
    var buf: [OPEN_BUF_BYTES]u8 = undefined;
    const opened = protection.openInitial(data, conn.initial_client, &buf) catch |err|
        switch (err) {
            // Any failure to open is reported as one outcome.
            else => return .decrypt_failed,
        };

    applyHandshakeFrames(conn, .initial, opened.payload);

    const handshake_bytes = conn.crypto_initial.readable();
    if (handshake_bytes.len < 4 or handshake_bytes[0] != 0x01) {
        return .{
            .initial_opened = opened.packet_number,
        };
    }

    const declared =
        (@as(usize, handshake_bytes[1]) << 16) |
        (@as(usize, handshake_bytes[2]) << 8) |
        handshake_bytes[3];
    if (handshake_bytes.len < 4 + declared) {
        return .{
            .initial_opened = opened.packet_number,
        };
    }

    const message = handshake_bytes[0 .. 4 + declared];

    return switch (tlz.handshake.parseClientHello(message)) {
        .ok => .{
            .client_hello = message.len,
        },
        .alert => .parse_alert,
    };
}

/// Apply the frames of an Initial or Handshake payload: CRYPTO feeds the Initial
/// stream, ACK retires flight packets, CONNECTION_CLOSE ends the connection. A
/// malformed frame or one past the buffer stops.
///
/// Note:
/// - Only an opened packet counts as activity. A ClientHello may span datagrams, and
///   without it the idle sweep drops the connection between them.
fn applyHandshakeFrames(conn: *Connection, space: Space, payload: []const u8) void {
    conn.last_activity_us = recovery.nowUs();

    var pos: usize = 0;
    while (pos < payload.len) {
        switch (payload[pos]) {
            0x02, 0x03 => {
                // The Initial and Handshake spaces always use exponent 3.
                const ack = flow.parseAck(payload[pos..], 3) catch |err| switch (err) {
                    // A malformed ACK ends the walk.
                    else => return,
                };
                conn.onHandshakeAck(space, ack, recovery.nowUs());
                pos += ack.consumed;
                continue;
            },
            0x1c => {
                const next = close.closeTransition(conn.close_state, .recv_close);
                conn.close_state = next orelse conn.close_state;

                return;
            },
            else => {},
        }

        const parsed = frame.parseFrame(payload[pos..]) catch |err| switch (err) {
            // A malformed frame ends the walk.
            else => return,
        };
        if (parsed.frame == .crypto and space == .initial) {
            const crypto = parsed.frame.crypto;
            conn.crypto_initial.insert(crypto.offset, crypto.data) catch |err| switch (err) {
                // A frame past the buffer ends the walk, the handshake stalls.
                error.ZixHttp3_CryptoStream_CryptoBufferExceeded => return,
            };
            if (conn.server_hello_sent) conn.flight.onRepeatedHello(recovery.nowUs());
        }

        if (parsed.len == 0) return;
        pos += parsed.len;
    }
}

/// Run one packet of a datagram through the engine.
fn servePacket(
    handler: HandlerFn,
    table: *ConnTable,
    pool: *reassembly.Pool,
    replies: *ReplyPool,
    dg: Datagram,
    tx: *SendBatch,
    fd: std.posix.socket_t,
    config: Config,
) void {
    const event = processDatagram(
        table,
        dg.data,
        config.cid_len,
        config.max_datagram_size,
        config.initial_window_packets,
    );
    switch (event) {
        .client_hello => |len| {
            log.logSystem(
                config,
                .INFO,
                "decrypted client Initial, parsed ClientHello ({d} bytes)",
                .{len},
            );
            handshake.sendServerHello(table, replies, dg.data, tx, fd, dg.from, config);
        },
        .initial_opened => |pn| log.logSystem(
            config,
            .INFO,
            "decrypted client Initial, packet number {d} (ClientHello incomplete)",
            .{pn},
        ),
        .parse_alert => log.logSystem(
            config,
            .INFO,
            "decrypted client Initial but ClientHello parse raised an alert",
            .{},
        ),
        .decrypt_failed => log.logSystem(
            config,
            .INFO,
            "long-header Initial failed to decrypt under the Initial keys",
            .{},
        ),
        .handshake_opened => log.logSystem(
            config,
            .INFO,
            "decrypted client Handshake packet",
            .{},
        ),
        .request_opened => {
            log.logSystem(config, .INFO, "decrypted client 1-RTT request", .{});
            respond.sendResponse(
                handler,
                table,
                pool,
                replies,
                dg.data,
                tx,
                fd,
                dg.from,
                config,
            );
        },
        .ignored, .demuxed => {},
    }
}
// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The reassembly pool could not be allocated
    ZixHttp3_Serve_OutOfMemory,
};

/// The most connections one worker tracks. The table is heap allocated, each
/// Connection is large.
pub const MAX_CONNECTIONS = 256;

/// The connection table of one worker, keyed by Connection ID.
pub const ConnTable = demux.Table(Connection, MAX_CONNECTIONS);

/// One send batch slot: the largest datagram the response path emits plus the
/// seal overhead.
///
/// Param:
/// config - Config (max_datagram_size)
///
/// Return:
/// - usize (bytes per slot)
pub fn sendSlotSize(config: Config) usize {
    const datagram_size: usize = std.math.cast(usize, config.max_datagram_size) orelse
        pump.MAX_SEND_DATAGRAM_SIZE;

    const capped = @min(datagram_size, pump.MAX_SEND_DATAGRAM_SIZE);

    return capped + protection.SHORT_SEAL_OVERHEAD_MAX;
}

/// The send batch buffer of one worker: send_batch slots.
///
/// Param:
/// config - Config (send_batch, max_datagram_size)
///
/// Return:
/// - usize (bytes)
pub fn sendBufBytes(config: Config) usize {
    return config.send_batch * sendSlotSize(config);
}

/// Open the worker's request reassembly pool from the config.
///
/// Param:
/// config - Config (allocator and pool knobs)
///
/// Return:
/// - reassembly.Pool
/// - Error.ZixHttp3_Serve_OutOfMemory
pub fn openReassemblyPool(config: Config) Error!reassembly.Pool {
    return reassembly.Pool.init(
        config.allocator,
        config.max_pending_request_streams,
        config.max_request_stream_bytes,
    ) catch |err| switch (err) {
        error.ZixHttp3_Pool_OutOfMemory => Error.ZixHttp3_Serve_OutOfMemory,
    };
}

/// Open the worker's pool of held packet copies.
///
/// Param:
/// config - Config (allocator)
///
/// Return:
/// - ReplyPool
/// - Error.ZixHttp3_Serve_OutOfMemory
pub fn openReplyPool(config: Config) Error!ReplyPool {
    return ReplyPool.init(
        config.allocator,
        ReplyPool.DEFAULT_SLOTS,
        pump.COALESCE_PAYLOAD_MAX,
    ) catch |err| switch (err) {
        error.ZixHttp3_ReplyPool_OutOfMemory => Error.ZixHttp3_Serve_OutOfMemory,
    };
}

/// The concurrent request streams one client may hold: config.max_streams,
/// capped at the send slots of a connection.
///
/// Param:
/// config - Config (max_streams)
///
/// Return:
/// - u32
pub fn streamWindow(config: Config) u32 {
    return @min(config.max_streams, Connection.MAX_SEND_STREAMS);
}

/// Demux one packet to its connection and open it with the keys of its level.
///
/// Note:
/// - An unknown DCID on a client Initial opens a connection, any other unknown
///   DCID is dropped.
/// - A 1-RTT payload is copied into the connection, capped at its buffer.
///
/// Param:
/// table - *ConnTable (the worker's connections)
/// data - []const u8 (one packet, a datagram may hold several)
/// cid_len - usize (our Connection ID length, for short headers)
/// max_datagram_size - u64 (the path MTU estimate)
/// initial_window_packets - usize (the initial congestion window)
///
/// Return:
/// - Event (what the datagram produced)
pub fn processDatagram(
    table: *ConnTable,
    data: []const u8,
    cid_len: usize,
    max_datagram_size: u64,
    initial_window_packets: usize,
) Event {
    if (data.len == 0) return .ignored;

    if (data[0] & 0x80 != 0) {
        const hdr = packet.parseLongHeader(data) catch |err|
            switch (err) {
                // Not a parseable long header.
                else => return .ignored,
            };
        const dcid = ConnId.fromSlice(hdr.dcid);

        const conn = table.find(&dcid) orelse blk: {
            if (hdr.packet_type != 0) return .demuxed;

            const fresh = Connection.init(hdr.dcid, max_datagram_size, initial_window_packets);
            break :blk table.put(dcid, fresh) orelse return .ignored;
        };
        conn.anti_amplification.onReceive(data.len);

        if (hdr.packet_type == 0) return openClientInitial(conn, data);

        if (hdr.packet_type == 2 and conn.handshake_ready) {
            var hbuf: [OPEN_BUF_BYTES]u8 = undefined;
            const opened = protection.openHandshake(data, conn.hs_keys.client, &hbuf);
            if (opened) |handshake_packet| {
                // Only the real peer holds these keys: its address is valid (RFC 9000 8.1).
                conn.anti_amplification.validated = true;
                // It read the ServerHello to get them (RFC 9001 4.9.1).
                if (conn.replies) |pool| conn.flight.releaseSpace(pool, .initial);
                applyHandshakeFrames(conn, .handshake, handshake_packet.payload);

                return .handshake_opened;
            } else |err| switch (err) {
                // A Handshake packet that fails to open is only demuxed.
                else => {},
            }
        }

        return .demuxed;
    }

    if (data.len < 1 + cid_len) return .ignored;

    const dcid = ConnId.fromSlice(data[1 .. 1 + cid_len]);
    const conn = table.find(&dcid) orelse return .demuxed;
    conn.anti_amplification.onReceive(data.len);
    if (!conn.app_ready) return .demuxed;

    var sbuf: [OPEN_BUF_BYTES]u8 = undefined;
    const largest_pn: ?u64 = if (conn.ack.have_largest) conn.ack.largest_pn else null;
    const opened = protection.openShort(
        data,
        conn.app_keys.client,
        conn.our_scid.len,
        largest_pn,
        &sbuf,
    ) catch |err| switch (err) {
        // A 1-RTT packet that fails to open is only demuxed.
        else => return .demuxed,
    };
    conn.ack.record(opened.packet_number);
    // The 1-RTT keys need the whole flight, so the client has it.
    conn.endFlight();

    const copied = @min(opened.payload.len, conn.app_payload_buf.len);
    @memcpy(conn.app_payload_buf[0..copied], opened.payload[0..copied]);
    conn.app_payload_len = copied;

    return .request_opened;
}

/// Run one datagram through the engine: demux and open it, answer a ClientHello
/// with the handshake, and answer a 1-RTT request with its responses.
///
/// Note:
/// - A datagram may hold several packets (RFC 9000 12.2), each is served in order.
///
/// Param:
/// handler - HandlerFn (the application handler)
/// table - *ConnTable (the worker's connections)
/// pool - *reassembly.Pool (the worker's pool)
/// replies - *ReplyPool (the worker's held packet copies)
/// dg - Datagram (the datagram and its sender)
/// tx - *SendBatch (the worker's send batch)
/// fd - std.posix.socket_t (the bound UDP socket)
/// config - Config (the server config)
///
/// Return:
/// - void
pub fn serveDatagram(
    handler: HandlerFn,
    table: *ConnTable,
    pool: *reassembly.Pool,
    replies: *ReplyPool,
    dg: Datagram,
    tx: *SendBatch,
    fd: std.posix.socket_t,
    config: Config,
) void {
    var rest = dg.data;
    while (rest.len > 0) {
        const len = packet.firstPacketLen(rest);
        const one: Datagram = .{
            .data = rest[0..len],
            .from = dg.from,
        };
        servePacket(handler, table, pool, replies, one, tx, fd, config);

        rest = rest[len..];
    }

    // A long header datagram may raise the send budget or show a lost flight packet.
    // Last, so an ACK later in it is applied first.
    if (dg.data.len > 0 and dg.data[0] & 0x80 != 0) {
        handshake.resumeFlight(table, dg.data, tx, fd, dg.from);
    }
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const Request = @import("../Request.zig");
const Response = @import("../Response.zig");
const Context = @import("../Context.zig");
const varint = @import("../quic/varint.zig");
const X25519 = std.crypto.dh.X25519;

const TEST_DCID = [_]u8{ 0x83, 0x94, 0xc8, 0xf0, 0x3e, 0x51, 0x57, 0x08 };
const TEST_SCID = [_]u8{ 0xc1, 0xc2, 0xc3, 0xc4 };
const TEST_PEER = std.mem.zeroes(std.posix.sockaddr.in6);
const CERT_PATH = "examples/certs/ecdsa_p256_cert.pem";
const KEY_PATH = "examples/certs/ecdsa_p256_key.pem";
const GET_HEX = "0b0011" ++ "010f" ++ "0000" ++ "d1" ++ "510a" ++ "2f626173656c696e6532";

const TEST_FD: std.posix.socket_t = if (@import("builtin").target.os.tag == .windows)
    std.os.windows.INVALID_HANDLE_VALUE
else
    -1;

fn testHex(comptime text: []const u8) [text.len / 2]u8 {
    var out: [text.len / 2]u8 = undefined;
    _ = std.fmt.hexToBytes(&out, text) catch |err| switch (err) {
        error.InvalidCharacter, error.InvalidLength, error.NoSpaceLeft => @panic("bad hex"),
    };

    return out;
}

/// A minimal TLS 1.3 ClientHello: TLS_AES_128_GCM_SHA256, X25519, ed25519 and
/// ecdsa_secp256r1_sha256, one X25519 key share.
fn testClientHello(out: []u8) []const u8 {
    const client_public = X25519.recoverPublicKey(@splat(0x24));
    const head = [_]u8{ 0x01, 0x00, 0x00, 0x00, 0x03, 0x03 };
    const after_random = [_]u8{ 0x00, 0x00, 0x02, 0x13, 0x01, 0x01, 0x00 };
    const versions = [_]u8{ 0x00, 0x2b, 0x00, 0x03, 0x02, 0x03, 0x04 };
    const groups = [_]u8{ 0x00, 0x0a, 0x00, 0x04, 0x00, 0x02, 0x00, 0x1d };
    const signatures = [_]u8{ 0x00, 0x0d, 0x00, 0x06, 0x00, 0x04, 0x08, 0x07, 0x04, 0x03 };
    const key_share = [_]u8{ 0x00, 0x33, 0x00, 0x26, 0x00, 0x24, 0x00, 0x1d, 0x00, 0x20 };
    const extensions = versions ++ groups ++ signatures ++ key_share;

    var len: usize = 0;
    @memcpy(out[len..][0..head.len], &head);
    len += head.len;
    @memset(out[len..][0..32], 0x11);
    len += 32;
    @memcpy(out[len..][0..after_random.len], &after_random);
    len += after_random.len;
    std.mem.writeInt(u16, out[len..][0..2], extensions.len + 32, .big);
    len += 2;
    @memcpy(out[len..][0..extensions.len], &extensions);
    len += extensions.len;
    @memcpy(out[len..][0..32], &client_public);
    len += 32;

    const body_len = len - 4;
    out[1] = @truncate(body_len >> 16);
    out[2] = @truncate(body_len >> 8);
    out[3] = @truncate(body_len);

    return out[0..len];
}

/// A client Initial carrying `crypto_bytes` in one CRYPTO frame at offset 0.
fn testInitial(out: []u8, crypto_bytes: []const u8) ![]const u8 {
    const conn = Connection.init(&TEST_DCID, 1200, 10);
    var payload: [1200]u8 = @splat(0);
    var pos: usize = 0;
    payload[pos] = 0x06;
    pos += 1;
    pos += varint.write(payload[pos..], 0);
    pos += varint.write(payload[pos..], crypto_bytes.len);
    @memcpy(payload[pos..][0..crypto_bytes.len], crypto_bytes);

    return protection.sealInitial(out, conn.initial_client, &TEST_DCID, &TEST_SCID, 0, &payload);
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

fn testTable() !*ConnTable {
    const table = try std.testing.allocator.create(ConnTable);
    table.* = .{};

    return table;
}

fn testHello(req: *const Request, res: *Response, ctx: *Context) anyerror!void {
    _ = ctx;
    res.send(req.path);
}

/// A connection that sent a ServerHello and one Handshake packet, both tracked.
fn testHandshakeConn(table: *ConnTable, replies: *ReplyPool) !*Connection {
    const fresh = Connection.init(&TEST_DCID, 1200, 10);
    const conn = table.put(fresh.dcid, fresh) orelse return error.TestUnexpectedResult;
    conn.replies = replies;
    conn.server_hello_sent = true;
    conn.handshake_ready = true;
    conn.hs_keys = std.mem.zeroes(@TypeOf(conn.hs_keys));

    for ([_]Space{ .initial, .handshake }) |space| {
        try std.testing.expect(conn.flight.push(replies.hold("crypto").?, space));
    }
    for (conn.flight.pending()) |*sent| {
        sent.markSent(conn.flight.takePacketNumber(sent.space), 1);
    }

    return conn;
}

/// A client Handshake packet with `payload`, addressed to TEST_DCID.
fn testClientHandshake(out: []u8, conn: *const Connection, payload: []const u8) ![]const u8 {
    const keys = conn.hs_keys.client;

    return protection.sealHandshake(out, keys, &TEST_DCID, &TEST_SCID, 0, payload);
}

test "zix http3 serve: serve, processDatagram demuxes an Initial by DCID" {
    const table = try testTable();
    defer std.testing.allocator.destroy(table);
    const initial = [_]u8{ 0xc3, 0x00, 0x00, 0x00, 0x01, 0x08 } ++ TEST_DCID ++
        [_]u8{ 0x04, 0x11, 0x22, 0x33, 0x44, 0x00 };

    _ = processDatagram(table, &initial, 8, 1200, 10);
    try std.testing.expectEqual(@as(usize, 1), table.count);

    _ = processDatagram(table, &initial, 8, 1200, 10);
    try std.testing.expectEqual(@as(usize, 1), table.count);

    const conn = table.find(&ConnId.fromSlice(&TEST_DCID)).?;
    try std.testing.expectEqual(@as(u64, 40), conn.anti_amplification.received);
}

test "zix http3 serve: serve, a junk Initial fails to decrypt" {
    const table = try testTable();
    defer std.testing.allocator.destroy(table);
    const initial = [_]u8{ 0xc3, 0x00, 0x00, 0x00, 0x01, 0x08 } ++ TEST_DCID ++
        [_]u8{ 0x04, 0x11, 0x22, 0x33, 0x44, 0x00 };

    try std.testing.expect(processDatagram(table, &initial, 8, 1200, 10) == .decrypt_failed);
}

test "zix http3 serve: serve, an empty datagram is ignored" {
    const table = try testTable();
    defer std.testing.allocator.destroy(table);

    try std.testing.expect(processDatagram(table, "", 8, 1200, 10) == .ignored);
}

test "zix http3 serve: serve, an unknown short header is only demuxed" {
    const table = try testTable();
    defer std.testing.allocator.destroy(table);
    const short = [_]u8{0x40} ++ TEST_DCID ++ [_]u8{ 0, 0, 0, 0 };

    try std.testing.expect(processDatagram(table, &short, 8, 1200, 10) == .demuxed);
    try std.testing.expect(processDatagram(table, short[0..4], 8, 1200, 10) == .ignored);
    try std.testing.expectEqual(@as(usize, 0), table.count);
}

test "zix http3 serve: serve, an unknown Handshake packet opens no connection" {
    const table = try testTable();
    defer std.testing.allocator.destroy(table);
    const hs = [_]u8{ 0xe3, 0x00, 0x00, 0x00, 0x01, 0x08 } ++ TEST_DCID ++
        [_]u8{ 0x04, 0x11, 0x22, 0x33, 0x44, 0x00 };

    try std.testing.expect(processDatagram(table, &hs, 8, 1200, 10) == .demuxed);
    try std.testing.expectEqual(@as(usize, 0), table.count);
}

test "zix http3 serve: serve, a sealed ClientHello Initial is parsed" {
    const table = try testTable();
    defer std.testing.allocator.destroy(table);
    var hello_buf: [256]u8 = undefined;
    const hello = testClientHello(&hello_buf);
    var out: [1400]u8 = undefined;

    const event = processDatagram(table, try testInitial(&out, hello), 8, 1200, 10);

    try std.testing.expectEqual(hello.len, event.client_hello);
}

test "zix http3 serve: serve, a partial ClientHello reports the packet number" {
    const table = try testTable();
    defer std.testing.allocator.destroy(table);
    var hello_buf: [256]u8 = undefined;
    const hello = testClientHello(&hello_buf);
    var out: [1400]u8 = undefined;

    const event = processDatagram(table, try testInitial(&out, hello[0..40]), 8, 1200, 10);

    try std.testing.expectEqual(@as(u64, 0), event.initial_opened);
}

test "zix http3 serve: serve, sendSlotSize caps at the send ceiling" {
    var config = testConfig();
    const overhead = protection.SHORT_SEAL_OVERHEAD_MAX;
    try std.testing.expectEqual(1200 + overhead, sendSlotSize(config));

    config.max_datagram_size = std.math.maxInt(u64);
    try std.testing.expectEqual(pump.MAX_SEND_DATAGRAM_SIZE + overhead, sendSlotSize(config));
    try std.testing.expectEqual(32 * sendSlotSize(config), sendBufBytes(config));
}

test "zix http3 serve: serve, openReassemblyPool follows the config" {
    var pool = try openReassemblyPool(testConfig());
    defer pool.deinit(std.testing.allocator);

    try std.testing.expectEqual(reassembly.DEFAULT_PENDING_STREAMS, pool.slots.len);
}

test "zix http3 serve: serve, streamWindow caps at the send slots" {
    var config = testConfig();
    try std.testing.expectEqual(@as(u32, 128), streamWindow(config));

    config.max_streams = 1000;
    try std.testing.expectEqual(@as(u32, Connection.MAX_SEND_STREAMS), streamWindow(config));

    config.max_streams = 10;
    try std.testing.expectEqual(@as(u32, 10), streamWindow(config));
}

test "zix http3 serve: serve, a handshake then a GET queues a response" {
    var ctx = try tlz.Context.init(std.testing.allocator, std.testing.io, .{
        .cert_path = CERT_PATH,
        .key_path = KEY_PATH,
        .alpn = &.{},
    });
    defer ctx.deinit();
    var config = testConfig();
    config.tls = &ctx;

    const table = try testTable();
    defer std.testing.allocator.destroy(table);
    var pool = try openReassemblyPool(config);
    defer pool.deinit(std.testing.allocator);
    var replies = try openReplyPool(config);
    defer replies.deinit(std.testing.allocator);
    var tx = try SendBatch.init(std.testing.allocator, 16, 16 * 1500);
    defer tx.deinit();

    var hello_buf: [256]u8 = undefined;
    var initial_buf: [1400]u8 = undefined;
    const initial = try testInitial(&initial_buf, testClientHello(&hello_buf));
    serveDatagram(testHello, table, &pool, &replies, .{
        .data = initial,
        .from = TEST_PEER,
    }, &tx, TEST_FD, config);

    const conn = table.find(&ConnId.fromSlice(&TEST_DCID)).?;
    try std.testing.expect(conn.app_ready);
    tx.reset();

    const get = testHex(GET_HEX);
    var short_buf: [256]u8 = undefined;
    const short = try protection.sealShort(
        &short_buf,
        conn.app_keys.client,
        conn.our_scid.slice(),
        0,
        &get,
    );
    serveDatagram(testHello, table, &pool, &replies, .{
        .data = short,
        .from = TEST_PEER,
    }, &tx, TEST_FD, config);

    try std.testing.expectEqual(@as(usize, 1), tx.count);
    try std.testing.expect(conn.first_response_sent);
    try std.testing.expect(conn.ack.have_largest);
    try std.testing.expectEqual(ReplyPool.DEFAULT_SLOTS - 1, replies.free_count);
}

test "zix http3 serve: serve, a Handshake ACK retires the whole flight" {
    const table = try testTable();
    defer std.testing.allocator.destroy(table);
    var replies = try openReplyPool(testConfig());
    defer replies.deinit(std.testing.allocator);
    const conn = try testHandshakeConn(table, &replies);

    var out: [128]u8 = undefined;
    const ack = try testClientHandshake(&out, conn, &.{ 0x02, 0, 0, 0, 0 });

    try std.testing.expect(processDatagram(table, ack, 8, 1200, 10) == .handshake_opened);
    try std.testing.expectEqual(@as(usize, 0), conn.flight.len);
    try std.testing.expectEqual(ReplyPool.DEFAULT_SLOTS, replies.free_count);
}

test "zix http3 serve: serve, a Handshake packet without an ACK retires the ServerHello" {
    const table = try testTable();
    defer std.testing.allocator.destroy(table);
    var replies = try openReplyPool(testConfig());
    defer replies.deinit(std.testing.allocator);
    const conn = try testHandshakeConn(table, &replies);

    var out: [128]u8 = undefined;
    const ping = try testClientHandshake(&out, conn, &.{ 0x01, 0, 0, 0 });
    _ = processDatagram(table, ping, 8, 1200, 10);

    try std.testing.expectEqual(@as(usize, 1), conn.flight.len);
    try std.testing.expectEqual(Space.handshake, conn.flight.packets[0].space);
}

test "zix http3 serve: serve, a CONNECTION_CLOSE in a Handshake packet drains" {
    const table = try testTable();
    defer std.testing.allocator.destroy(table);
    var replies = try openReplyPool(testConfig());
    defer replies.deinit(std.testing.allocator);
    const conn = try testHandshakeConn(table, &replies);

    var out: [128]u8 = undefined;
    const closing = try testClientHandshake(&out, conn, &.{ 0x1c, 0x41, 0x2a, 0, 0 });
    _ = processDatagram(table, closing, 8, 1200, 10);

    try std.testing.expect(conn.close_state == .draining);
}

test "zix http3 serve: serve, a repeated ClientHello sends the flight again" {
    const table = try testTable();
    defer std.testing.allocator.destroy(table);
    var pool = try openReassemblyPool(testConfig());
    defer pool.deinit(std.testing.allocator);
    var replies = try openReplyPool(testConfig());
    defer replies.deinit(std.testing.allocator);
    var tx = try SendBatch.init(std.testing.allocator, 16, 16 * 1500);
    defer tx.deinit();
    const conn = try testHandshakeConn(table, &replies);

    var hello_buf: [256]u8 = undefined;
    var initial_buf: [1400]u8 = undefined;
    const initial = try testInitial(&initial_buf, testClientHello(&hello_buf));
    serveDatagram(testHello, table, &pool, &replies, .{
        .data = initial,
        .from = TEST_PEER,
    }, &tx, TEST_FD, testConfig());

    try std.testing.expectEqual(@as(usize, 2), tx.count);
    try std.testing.expectEqual(@as(u32, 1), conn.flight.packets[0].packet_number);
}

test "zix http3 serve: serve, every packet of a datagram is served" {
    const table = try testTable();
    defer std.testing.allocator.destroy(table);
    var pool = try openReassemblyPool(testConfig());
    defer pool.deinit(std.testing.allocator);
    var replies = try openReplyPool(testConfig());
    defer replies.deinit(std.testing.allocator);
    var tx = try SendBatch.init(std.testing.allocator, 16, 16 * 1500);
    defer tx.deinit();
    const conn = try testHandshakeConn(table, &replies);

    var datagram: [1600]u8 = undefined;
    var hello_buf: [256]u8 = undefined;
    const first = try testInitial(&datagram, testClientHello(&hello_buf)[0..40]);
    const second = try testClientHandshake(
        datagram[first.len..],
        conn,
        &.{ 0x02, 0, 0, 0, 0 },
    );
    serveDatagram(testHello, table, &pool, &replies, .{
        .data = datagram[0 .. first.len + second.len],
        .from = TEST_PEER,
    }, &tx, TEST_FD, testConfig());

    try std.testing.expect(conn.crypto_initial.readableLen() == 40);
    try std.testing.expect(conn.anti_amplification.validated);
    try std.testing.expectEqual(@as(usize, 0), conn.flight.len);
}

test "zix http3 serve: serve, a partial ClientHello counts as activity" {
    const table = try testTable();
    defer std.testing.allocator.destroy(table);
    var hello_buf: [256]u8 = undefined;
    var out: [1400]u8 = undefined;
    const before_us = recovery.nowUs();

    const partial = try testInitial(&out, testClientHello(&hello_buf)[0..40]);
    _ = processDatagram(table, partial, 8, 1200, 10);

    const conn = table.find(&ConnId.fromSlice(&TEST_DCID)).?;
    try std.testing.expect(conn.last_activity_us >= before_us);
}

