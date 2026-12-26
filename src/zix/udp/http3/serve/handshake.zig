//! ZIX Http3 serve handshake
//!
//! ### file: src/zix/udp/http3/serve/handshake.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The server side of the QUIC handshake: answer a complete ClientHello with
//! the ServerHello Initial and the Handshake flight, and derive the 1-RTT keys.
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
const Config = @import("../Config.zig");
const ConnId = @import("../quic/ConnId.zig");
const Connection = @import("../quic/Connection.zig");
const ReplyPool = @import("../quic/ReplyPool.zig");
const SendBatch = @import("../../datagram/SendBatch.zig");
const Space = @import("../quic/space.zig").Space;
const flight = @import("../quic/flight.zig");
const keyschedule = @import("../quic/keyschedule.zig");
const log = @import("../log.zig");
const packet = @import("../quic/packet.zig");
const protection = @import("../quic/protection.zig");
const pump = @import("pump.zig");
const recovery = @import("../quic/recovery.zig");
const serve = @import("serve.zig");
const serverhello = @import("../quic/serverhello.zig");
const transport_params = @import("../quic/transport_params.zig");
const varint = @import("../quic/varint.zig");

// --------------------------------------------------------- //
// Private:

/// Bytes of one handshake datagram: the ServerHello Initial or a Handshake packet.
const HANDSHAKE_DATAGRAM_BYTES: usize = 1500;

/// What sealing adds to a payload at most: the long header with two 20-byte
/// connection IDs, the empty Token of an Initial, a 4 byte packet number, and the
/// tag.
const SEAL_OVERHEAD: usize = 1 + 4 + 1 + 20 + 1 + 20 + 1 + 4 + 4 + 16;

/// A CRYPTO frame header: the type, the offset, and the length.
const CRYPTO_HEADER_MAX: usize = 1 + 4 + 4;

/// Flight bytes per Handshake packet, so its payload fits one held slot.
const FLIGHT_CHUNK: usize = pump.COALESCE_PAYLOAD_MAX - CRYPTO_HEADER_MAX;

/// Seal one payload as an Initial or Handshake packet and send it, when the 3x
/// budget of an unvalidated address allows it (RFC 9000 8.1).
///
/// Return:
/// - ?u32 (the packet number it took, null when it must wait)
fn sendPacket(
    conn: *Connection,
    tx: *SendBatch,
    fd: std.posix.socket_t,
    peer: std.posix.sockaddr.in6,
    space: Space,
    payload: []const u8,
) ?u32 {
    if (!conn.maySend(payload.len + SEAL_OVERHEAD)) return null;

    const packet_number = conn.flight.takePacketNumber(space);
    const dcid = conn.peer_scid.slice();
    const scid = conn.our_scid.slice();

    var out: [HANDSHAKE_DATAGRAM_BYTES]u8 = undefined;
    const attempt = if (space == .initial)
        protection.sealInitial(&out, conn.initial_server, dcid, scid, packet_number, payload)
    else
        protection.sealHandshake(&out, conn.hs_keys.server, dcid, scid, packet_number, payload);
    const sealed = attempt catch |err| switch (err) {
        // The payload is bounded by one held slot, so it always fits.
        else => return null,
    };
    conn.anti_amplification.onSend(sealed.len);
    queueNow(tx, fd, peer, sealed);

    return packet_number;
}

/// Track one payload until the client acknowledges it. Without room to hold it the
/// packet goes out at once and is never sent again.
///
/// Return:
/// - bool (false when it could neither be held nor sent)
fn trackPacket(
    conn: *Connection,
    replies: *ReplyPool,
    tx: *SendBatch,
    fd: std.posix.socket_t,
    peer: std.posix.sockaddr.in6,
    space: Space,
    payload: []const u8,
) bool {
    if (replies.hold(payload)) |slot| {
        if (conn.flight.push(slot, space)) return true;

        replies.release(slot);
    }

    return sendPacket(conn, tx, fd, peer, space, payload) != null;
}

/// Split the flight into CRYPTO frames, one Handshake packet each, and track them.
///
/// Return:
/// - bool (false when a packet could neither go out nor be held)
fn trackFlight(
    conn: *Connection,
    replies: *ReplyPool,
    tx: *SendBatch,
    fd: std.posix.socket_t,
    peer: std.posix.sockaddr.in6,
    messages: []const u8,
) bool {
    var offset: usize = 0;
    while (offset < messages.len) {
        const chunk = messages[offset..][0..@min(FLIGHT_CHUNK, messages.len - offset)];

        var payload: [pump.COALESCE_PAYLOAD_MAX]u8 = undefined;
        payload[0] = 0x06;
        var pos: usize = 1;
        pos += varint.write(payload[pos..], offset);
        pos += varint.write(payload[pos..], chunk.len);
        @memcpy(payload[pos..][0..chunk.len], chunk);
        pos += chunk.len;
        offset += chunk.len;

        if (!trackPacket(conn, replies, tx, fd, peer, .handshake, payload[0..pos])) return false;
    }

    return true;
}

/// Fill `buf` with secure random bytes.
///
/// Return:
/// - bool (false when the system has no entropy, the handshake is skipped)
fn secureRandom(io: std.Io, buf: []u8) bool {
    io.randomSecure(buf) catch |err| switch (err) {
        error.EntropyUnavailable, error.Canceled => return false,
    };

    return true;
}

/// Queue one handshake datagram and send it now. A full batch is flushed first,
/// so a ServerHello is never dropped for room.
fn queueNow(
    tx: *SendBatch,
    fd: std.posix.socket_t,
    peer: std.posix.sockaddr.in6,
    bytes: []const u8,
) void {
    if (!tx.queue(peer, bytes)) {
        flushBestEffort(tx, fd);
        _ = tx.queue(peer, bytes);
    }

    flushBestEffort(tx, fd);
}

/// Flush the batch. A failure keeps the batch for the loop's next flush.
fn flushBestEffort(tx: *SendBatch, fd: std.posix.socket_t) void {
    tx.flush(fd) catch |err| switch (err) {
        // Best effort: the replies stay queued for the loop's flush.
        error.ZixUdp_SendBatch_SendFailed, error.ZixUdp_SendBatch_OutOfMemory => {},
    };
}

/// The complete ClientHello at the head of the Initial CRYPTO stream.
fn completeClientHello(handshake_bytes: []const u8) ?[]const u8 {
    if (handshake_bytes.len < 4 or handshake_bytes[0] != 0x01) return null;

    const declared =
        (@as(usize, handshake_bytes[1]) << 16) |
        (@as(usize, handshake_bytes[2]) << 8) |
        handshake_bytes[3];
    if (handshake_bytes.len < 4 + declared) return null;

    return handshake_bytes[0 .. 4 + declared];
}

// --------------------------------------------------------- //
// Public:

/// Answer a complete ClientHello: send the ServerHello Initial, derive the
/// Handshake keys, then send the Handshake flight (EncryptedExtensions,
/// Certificate, CertificateVerify, Finished) and derive the 1-RTT keys.
///
/// Note:
/// - The flight is split over as many packets as the certificate chain needs.
/// - Every packet is held until the client acknowledges it, sendWaiting sends a
///   lost one again.
/// - Runs once per connection. A retransmitted Initial refreshes the peer
///   address and the activity time only.
/// - Without config.tls only the ServerHello goes out.
/// - Our Source Connection ID is added as a table alias, so short header
///   packets addressed to it find the connection.
///
/// Param:
/// table - *serve.ConnTable (the worker's connections)
/// replies - *ReplyPool (holds the packets until they are acknowledged)
/// data - []const u8 (the client Initial datagram)
/// tx - *SendBatch (the worker's send batch)
/// fd - std.posix.socket_t (the bound UDP socket)
/// peer - std.posix.sockaddr.in6 (the client address)
/// config - Config (cid_len, tls, idle and stream limits, logger)
///
/// Return:
/// - void
pub fn sendServerHello(
    table: *serve.ConnTable,
    replies: *ReplyPool,
    data: []const u8,
    tx: *SendBatch,
    fd: std.posix.socket_t,
    peer: std.posix.sockaddr.in6,
    config: Config,
) void {
    const hdr = packet.parseLongHeader(data) catch |err| switch (err) {
        // Not a long header: nothing to answer.
        else => return,
    };
    if (hdr.packet_type != 0) return;

    const dcid = ConnId.fromSlice(hdr.dcid);
    const conn = table.find(&dcid) orelse return;
    conn.peer_addr = peer;
    conn.last_activity_us = recovery.nowUs();
    if (conn.server_hello_sent) return;

    const client_hello = completeClientHello(conn.crypto_initial.readable()) orelse return;
    const hello = switch (tlz.handshake.parseClientHello(client_hello)) {
        .ok => |parsed| parsed,
        .alert => return,
    };

    if (transport_params.fromClientHello(client_hello)) |params| {
        conn.client_max_data = params.initial_max_data;
        conn.client_max_stream_data = params.initial_max_stream_data_bidi_local;
        conn.ack_delay_exponent = params.ack_delay_exponent;
        conn.client_max_udp_payload = params.max_udp_payload_size;
    }

    const cid_len: usize = @min(config.cid_len, 20);
    var scid_bytes: [20]u8 = undefined;
    var server_random: [32]u8 = undefined;
    var ephemeral: [32]u8 = undefined;
    const seeded =
        secureRandom(config.io, scid_bytes[0..cid_len]) and
        secureRandom(config.io, &server_random) and
        secureRandom(config.io, &ephemeral);
    if (!seeded) {
        log.logSystem(config, .WARN, "ServerHello skipped: no secure random", .{});

        return;
    }
    conn.our_scid = ConnId.fromSlice(scid_bytes[0..cid_len]);
    table.addAlias(conn.our_scid, conn);

    var frame_buf: [serverhello.SERVER_HELLO_MAX]u8 = undefined;
    const built = serverhello.buildServerHello(
        &frame_buf,
        &hello,
        client_hello,
        server_random,
        ephemeral,
    ) orelse {
        log.logSystem(
            config,
            .WARN,
            "ServerHello not built (no X25519 share or negotiation declined)",
            .{},
        );

        return;
    };

    conn.handshake_shared = built.shared;
    conn.hs_keys = built.keys;
    conn.handshake_transcript = built.transcript;
    conn.handshake_ready = true;
    conn.server_hello_sent = true;

    conn.replies = replies;
    conn.peer_scid = ConnId.fromSlice(hdr.scid);
    if (!trackPacket(conn, replies, tx, fd, peer, .initial, built.frames)) {
        log.logSystem(config, .WARN, "ServerHello dropped: no room to hold it", .{});
    }
    defer sendWaiting(conn, tx, fd, peer);
    log.logSystem(
        config,
        .INFO,
        "ServerHello ready ({d} bytes), Handshake keys derived",
        .{built.frames.len},
    );

    const tls_ctx = config.tls orelse return;
    const opts = tls_ctx.handshakeOptions(ephemeral, server_random, @splat(0));

    var flight_buf: [flight.MAX_FLIGHT_BYTES]u8 = undefined;
    const messages = flight.buildHandshakeFlight(
        &flight_buf,
        conn.hs_keys.server_traffic,
        &conn.handshake_transcript,
        opts.certificate_der,
        opts.intermediates_der,
        opts.signing_key,
        conn.dcid.slice(),
        conn.our_scid.slice(),
        config.max_idle_ms,
        serve.streamWindow(config),
    ) orelse {
        log.logSystem(config, .WARN, "Handshake flight not built", .{});

        return;
    };

    if (!trackFlight(conn, replies, tx, fd, peer, messages)) {
        log.logSystem(config, .WARN, "Handshake flight cut: no room to hold it", .{});
    }
    log.logSystem(
        config,
        .INFO,
        "Handshake flight ({d} bytes): EE + Cert + CertVerify + Finished",
        .{messages.len},
    );

    conn.app_keys = keyschedule.applicationKeys(
        conn.hs_keys.handshake_secret,
        conn.handshake_transcript.current(),
    );
    conn.app_ready = true;
}

/// Send the flight packets that wait: never sent, lost, or timed out. What the
/// budget of an unvalidated address does not allow keeps waiting.
///
/// Param:
/// conn - *Connection (the connection)
/// tx - *SendBatch (the worker's send batch)
/// fd - std.posix.socket_t (the bound UDP socket)
/// peer - std.posix.sockaddr.in6 (the client address)
///
/// Return:
/// - void
pub fn sendWaiting(
    conn: *Connection,
    tx: *SendBatch,
    fd: std.posix.socket_t,
    peer: std.posix.sockaddr.in6,
) void {
    const pool = conn.replies orelse return;

    for (conn.flight.pending()) |*waiting| {
        if (!waiting.waiting) continue;

        const payload = pool.get(waiting.slot);
        const number = sendPacket(conn, tx, fd, peer, waiting.space, payload) orelse return;
        waiting.markSent(number, recovery.nowUs());
    }
}

/// Send what waits on the connection a long header packet belongs to: the packet
/// may have raised the budget or shown a loss.
///
/// Param:
/// table - *serve.ConnTable (the worker's connections)
/// data - []const u8 (a long header packet from the client)
/// tx - *SendBatch (the worker's send batch)
/// fd - std.posix.socket_t (the bound UDP socket)
/// peer - std.posix.sockaddr.in6 (the client address)
///
/// Return:
/// - void
pub fn resumeFlight(
    table: *serve.ConnTable,
    data: []const u8,
    tx: *SendBatch,
    fd: std.posix.socket_t,
    peer: std.posix.sockaddr.in6,
) void {
    const hdr = packet.parseLongHeader(data) catch |err| switch (err) {
        // Not a long header: nothing to resume.
        else => return,
    };
    const conn = table.find(&ConnId.fromSlice(hdr.dcid)) orelse return;

    sendWaiting(conn, tx, fd, peer);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const X25519 = std.crypto.dh.X25519;

const TEST_DCID = [_]u8{ 0x83, 0x94, 0xc8, 0xf0, 0x3e, 0x51, 0x57, 0x08 };
const TEST_SCID = [_]u8{ 0xc1, 0xc2, 0xc3, 0xc4 };
const TEST_PEER = std.mem.zeroes(std.posix.sockaddr.in6);
const CERT_PATH = "examples/certs/ecdsa_p256_cert.pem";
const KEY_PATH = "examples/certs/ecdsa_p256_key.pem";

const TEST_FD: std.posix.socket_t = if (@import("builtin").target.os.tag == .windows)
    std.os.windows.INVALID_HANDLE_VALUE
else
    -1;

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

fn testConfig() Config {
    return .{
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        .ip = "127.0.0.1",
        .port = 0,
        .dispatch_model = .ASYNC,
    };
}

/// A table holding one connection for TEST_DCID, its Initial CRYPTO stream
/// filled with `crypto_bytes`.
fn testTable(crypto_bytes: []const u8) !*serve.ConnTable {
    const table = try std.testing.allocator.create(serve.ConnTable);
    table.* = .{};

    const conn = Connection.init(&TEST_DCID, 1200, 10);
    const slot = table.put(conn.dcid, conn) orelse return error.TestUnexpectedResult;
    try slot.crypto_initial.insert(0, crypto_bytes);
    slot.anti_amplification.onReceive(1200);

    return table;
}

/// A client Initial datagram for TEST_DCID. Only its long header is read.
fn testInitial(out: []u8) ![]const u8 {
    const conn = Connection.init(&TEST_DCID, 1200, 10);
    const payload: [32]u8 = @splat(0);

    return protection.sealInitial(out, conn.initial_client, &TEST_DCID, &TEST_SCID, 0, &payload);
}

fn testReplies() !ReplyPool {
    return ReplyPool.init(std.testing.allocator, 16, pump.COALESCE_PAYLOAD_MAX);
}

/// The TEST_DCID connection, ready to seal Handshake packets.
fn testFlightConn(table: *serve.ConnTable, replies: *ReplyPool) *Connection {
    const conn = table.find(&ConnId.fromSlice(&TEST_DCID)).?;
    conn.replies = replies;
    conn.hs_keys = std.mem.zeroes(@TypeOf(conn.hs_keys));

    return conn;
}

test "zix http3 serve: handshake, completeClientHello waits for the declared length" {
    const partial = [_]u8{ 0x01, 0x00, 0x00, 0x05, 0xaa };
    const whole = [_]u8{ 0x01, 0x00, 0x00, 0x01, 0xaa, 0xbb };

    try std.testing.expect(completeClientHello(&partial) == null);
    try std.testing.expectEqual(@as(usize, 5), completeClientHello(&whole).?.len);
    try std.testing.expect(completeClientHello(&.{ 0x02, 0, 0, 0 }) == null);
}

test "zix http3 serve: handshake, a ClientHello without TLS sends only the ServerHello" {
    var hello_buf: [256]u8 = undefined;
    const table = try testTable(testClientHello(&hello_buf));
    defer std.testing.allocator.destroy(table);
    var tx = try SendBatch.init(std.testing.allocator, 16, 16 * 1500);
    defer tx.deinit();
    var dgram_buf: [256]u8 = undefined;

    var replies = try testReplies();
    defer replies.deinit(std.testing.allocator);
    const initial = try testInitial(&dgram_buf);
    sendServerHello(table, &replies, initial, &tx, TEST_FD, TEST_PEER, testConfig());

    const conn = table.find(&ConnId.fromSlice(&TEST_DCID)).?;
    try std.testing.expect(conn.server_hello_sent);
    try std.testing.expect(conn.handshake_ready);
    try std.testing.expect(!conn.app_ready);
    try std.testing.expectEqual(@as(usize, 1), tx.count);
    try std.testing.expectEqual(@as(u8, 8), conn.our_scid.len);
    try std.testing.expect(table.find(&conn.our_scid) == conn);
}

test "zix http3 serve: handshake, a TLS context sends the flight and sets 1-RTT keys" {
    var ctx = try tlz.Context.init(std.testing.allocator, std.testing.io, .{
        .cert_path = CERT_PATH,
        .key_path = KEY_PATH,
        .alpn = &.{},
    });
    defer ctx.deinit();
    var config = testConfig();
    config.tls = &ctx;

    var hello_buf: [256]u8 = undefined;
    const table = try testTable(testClientHello(&hello_buf));
    defer std.testing.allocator.destroy(table);
    var tx = try SendBatch.init(std.testing.allocator, 16, 16 * 1500);
    defer tx.deinit();
    var dgram_buf: [256]u8 = undefined;

    var replies = try testReplies();
    defer replies.deinit(std.testing.allocator);
    const initial = try testInitial(&dgram_buf);
    sendServerHello(table, &replies, initial, &tx, TEST_FD, TEST_PEER, config);

    const conn = table.find(&ConnId.fromSlice(&TEST_DCID)).?;
    try std.testing.expect(conn.app_ready);
    try std.testing.expectEqual(@as(usize, 2), tx.count);
    try std.testing.expectEqual(@as(usize, 2), conn.flight.len);
    try std.testing.expectEqualSlices(u8, &TEST_SCID, conn.peer_scid.slice());
}

test "zix http3 serve: handshake, a retransmitted Initial sends nothing more" {
    var hello_buf: [256]u8 = undefined;
    const table = try testTable(testClientHello(&hello_buf));
    defer std.testing.allocator.destroy(table);
    var tx = try SendBatch.init(std.testing.allocator, 16, 16 * 1500);
    defer tx.deinit();
    var dgram_buf: [256]u8 = undefined;
    const initial = try testInitial(&dgram_buf);

    var replies = try testReplies();
    defer replies.deinit(std.testing.allocator);
    sendServerHello(table, &replies, initial, &tx, TEST_FD, TEST_PEER, testConfig());
    sendServerHello(table, &replies, initial, &tx, TEST_FD, TEST_PEER, testConfig());

    try std.testing.expectEqual(@as(usize, 1), tx.count);
}

test "zix http3 serve: handshake, an incomplete ClientHello waits" {
    var hello_buf: [256]u8 = undefined;
    const hello = testClientHello(&hello_buf);
    const table = try testTable(hello[0 .. hello.len - 1]);
    defer std.testing.allocator.destroy(table);
    var tx = try SendBatch.init(std.testing.allocator, 16, 16 * 1500);
    defer tx.deinit();
    var dgram_buf: [256]u8 = undefined;

    var replies = try testReplies();
    defer replies.deinit(std.testing.allocator);
    const initial = try testInitial(&dgram_buf);
    sendServerHello(table, &replies, initial, &tx, TEST_FD, TEST_PEER, testConfig());

    const conn = table.find(&ConnId.fromSlice(&TEST_DCID)).?;
    try std.testing.expect(!conn.server_hello_sent);
    try std.testing.expectEqual(@as(usize, 0), tx.count);
}

test "zix http3 serve: handshake, a short header datagram is ignored" {
    const table = try testTable("");
    defer std.testing.allocator.destroy(table);
    var tx = try SendBatch.init(std.testing.allocator, 16, 16 * 1500);
    defer tx.deinit();
    const short = [_]u8{0x40} ++ TEST_DCID ++ [_]u8{ 0, 0, 0, 0 };

    var replies = try testReplies();
    defer replies.deinit(std.testing.allocator);
    sendServerHello(table, &replies, &short, &tx, TEST_FD, TEST_PEER, testConfig());

    try std.testing.expectEqual(@as(usize, 0), tx.count);
}

test "zix http3 serve: handshake, a flight past the 3x budget waits then resumes" {
    var hello_buf: [256]u8 = undefined;
    const table = try testTable(testClientHello(&hello_buf));
    defer std.testing.allocator.destroy(table);
    var tx = try SendBatch.init(std.testing.allocator, 16, 16 * 1500);
    defer tx.deinit();
    var replies = try testReplies();
    defer replies.deinit(std.testing.allocator);
    const conn = testFlightConn(table, &replies);
    const messages: [5000]u8 = @splat(0xab);

    try std.testing.expect(trackFlight(conn, &replies, &tx, TEST_FD, TEST_PEER, &messages));
    sendWaiting(conn, &tx, TEST_FD, TEST_PEER);
    try std.testing.expectEqual(@as(usize, 3), tx.count);
    try std.testing.expect(conn.anti_amplification.sent <= 3600);

    var dgram_buf: [256]u8 = undefined;
    const datagram = try testInitial(&dgram_buf);
    resumeFlight(table, datagram, &tx, TEST_FD, TEST_PEER);
    try std.testing.expectEqual(@as(usize, 3), tx.count);

    conn.anti_amplification.validated = true;
    resumeFlight(table, datagram, &tx, TEST_FD, TEST_PEER);
    try std.testing.expectEqual(@as(usize, 5), tx.count);
    try std.testing.expectEqual(@as(usize, 5), conn.flight.len);
}

test "zix http3 serve: handshake, a lost packet goes out again under a new number" {
    const table = try testTable("");
    defer std.testing.allocator.destroy(table);
    var tx = try SendBatch.init(std.testing.allocator, 16, 16 * 1500);
    defer tx.deinit();
    var replies = try testReplies();
    defer replies.deinit(std.testing.allocator);
    const conn = testFlightConn(table, &replies);
    const messages: [100]u8 = @splat(0xab);
    try std.testing.expect(trackFlight(conn, &replies, &tx, TEST_FD, TEST_PEER, &messages));
    sendWaiting(conn, &tx, TEST_FD, TEST_PEER);

    conn.flight.packets[0].waiting = true;
    sendWaiting(conn, &tx, TEST_FD, TEST_PEER);

    try std.testing.expectEqual(@as(usize, 2), tx.count);
    try std.testing.expectEqual(@as(u32, 1), conn.flight.packets[0].packet_number);
    try std.testing.expect(!conn.flight.packets[0].waiting);
}

test "zix http3 serve: handshake, a full pool sends the flight untracked" {
    const table = try testTable("");
    defer std.testing.allocator.destroy(table);
    var tx = try SendBatch.init(std.testing.allocator, 16, 16 * 1500);
    defer tx.deinit();
    var replies = try ReplyPool.init(std.testing.allocator, 1, pump.COALESCE_PAYLOAD_MAX);
    defer replies.deinit(std.testing.allocator);
    const conn = testFlightConn(table, &replies);
    const messages: [2000]u8 = @splat(0xab);

    try std.testing.expect(trackFlight(conn, &replies, &tx, TEST_FD, TEST_PEER, &messages));

    try std.testing.expectEqual(@as(usize, 1), tx.count);
    try std.testing.expectEqual(@as(usize, 1), conn.flight.len);
}

test "zix http3 serve: handshake, dropping a connection gives its flight back" {
    const table = try testTable("");
    defer std.testing.allocator.destroy(table);
    var tx = try SendBatch.init(std.testing.allocator, 16, 16 * 1500);
    defer tx.deinit();
    var replies = try testReplies();
    defer replies.deinit(std.testing.allocator);
    const conn = testFlightConn(table, &replies);
    const messages: [2000]u8 = @splat(0xab);

    try std.testing.expect(trackFlight(conn, &replies, &tx, TEST_FD, TEST_PEER, &messages));
    try std.testing.expectEqual(@as(usize, 14), replies.free_count);

    conn.releaseAllReplies();
    try std.testing.expectEqual(@as(usize, 16), replies.free_count);
}

