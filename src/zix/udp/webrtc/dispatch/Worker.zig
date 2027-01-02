//! ZIX Webrtc dispatch Worker
//!
//! ### file: src/zix/udp/webrtc/dispatch/Worker.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One dispatch worker: the peers it holds, the batch its replies go out in, and the fixed order
//! it answers them in.
//!
//! ### note:
//!
//! - Every model builds one of these, so the three loops differ only in how they learn that a
//!   datagram arrived.
//! - Order per peer: send what the peer owes, run the handler, send what the handler produced.
//!   Connection.handle clears its outbound queue first, so skipping a drain loses replies.
//! - Nothing here reads a clock. The caller passes the time in, so a test needs no waiting.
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
const HandlerFn = @import("../handler.zig").HandlerFn;
const PortableSink = @import("../../datagram/PortableSink.zig");
const SendBatch = @import("../../datagram/SendBatch.zig");
const ServerConfig = @import("../ServerConfig.zig");
const address_mod = @import("../../datagram/address.zig");
const connection = @import("../connection.zig");
const fanout = @import("../fanout.zig");
const log = @import("../log.zig");
const options_mod = @import("options.zig");
const secrets = @import("secrets.zig");
const table = @import("../table.zig");

const IpAddress = std.Io.net.IpAddress;

// --------------------------------------------------------- //
// Fields:

config: ServerConfig,
/// What every peer this worker opens is built with.
options: connection.Options,
peers: table.Table,
/// Replies waiting to go out, for every peer of this worker.
tx: SendBatch,
/// One outbound datagram, on its way from a peer into the batch.
out: []u8,
/// Where the batch flushes. Ignored when the batch has a portable sink.
fd: std.posix.socket_t,

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// Replies queued before the batch goes on the wire to make room. Sized for a wake that answers
/// a handful of peers, each owing a handshake flight.
const SEND_BATCH: usize = 64;

/// Map a send batch error onto the same condition of this module.
fn sendBatchError(err: SendBatch.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixUdp_SendBatch_OutOfMemory => Error.ZixWebrtc_Worker_OutOfMemory,
        error.ZixUdp_SendBatch_SendFailed => Error.ZixWebrtc_Worker_SendFailed,
    };
}

/// Map a peer table error onto the same condition of this module.
fn tableError(err: table.Table.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_Table_OutOfMemory => Error.ZixWebrtc_Worker_OutOfMemory,
    };
}

/// The construction both init functions end in.
fn build(
    config: ServerConfig,
    fd: std.posix.socket_t,
    portable: ?PortableSink,
) Error!Self {
    const options = options_mod.fromConfig(config) orelse {
        return Error.ZixWebrtc_Worker_NoSigningKey;
    };
    const datagram_bytes = options_mod.sendBufBytes(config);

    var peers = table.Table.init(
        config.allocator,
        config.max_peers,
    ) catch |err| return tableError(err);
    errdefer peers.deinit();

    var tx = SendBatch.init(
        config.allocator,
        SEND_BATCH,
        SEND_BATCH * datagram_bytes,
    ) catch |err| return sendBatchError(err);
    errdefer tx.deinit();

    tx.portable = portable;

    const out = config.allocator.alloc(u8, datagram_bytes) catch |err| switch (err) {
        error.OutOfMemory => return Error.ZixWebrtc_Worker_OutOfMemory,
    };

    return .{
        .config = config,
        .options = options,
        .peers = peers,
        .tx = tx,
        .out = out,
        .fd = fd,
    };
}

/// The peer at address, opened when it is new. Null when it cannot be opened.
fn peerAt(self: *Self, address: IpAddress, now_ms: u64) ?*connection.Connection {
    if (self.peers.find(address)) |peer| return peer;

    const drawn = secrets.draw(self.config.io) orelse {
        log.logSystem(self.config, .ERROR, "no system entropy, a new peer is dropped", .{});

        return null;
    };

    const opened = self.peers.acquire(
        address,
        self.options,
        drawn,
        now_ms,
    ) catch |err| switch (err) {
        error.ZixWebrtc_Table_OutOfMemory => {
            log.logPeer(self.config, .WARN, "could not open a peer: {s}", .{@errorName(err)});

            return null;
        },
    };

    if (opened == null) log.logPeer(
        self.config,
        .WARN,
        "peer table is full ({d}), dropping a datagram from a new address",
        .{self.peers.live},
    );

    return opened;
}

/// Put one datagram in the batch, flushing first when the batch is full.
fn queueDatagram(self: *Self, address: IpAddress, packet: []const u8) void {
    const destination = address_mod.ipToSockaddr6(address);

    if (self.tx.queue(destination, packet)) return;

    self.flush();

    if (!self.tx.queue(destination, packet)) log.logPeer(
        self.config,
        .WARN,
        "dropped a {d} byte reply the send batch could not hold",
        .{packet.len},
    );
}

/// Move everything one peer has waiting into the batch.
fn queueOutbound(self: *Self, peer: *connection.Connection, now_ms: u64) void {
    while (true) {
        const packet = peer.nextOutbound(now_ms, self.out) catch |err| {
            log.logPeer(self.config, .WARN, "peer could not send: {s}", .{@errorName(err)});

            return;
        };

        self.queueDatagram(peer.address, packet orelse return);
    }
}

/// Answer one peer: send what it owes, run the handler, send what the handler produced.
fn drainPeer(
    self: *Self,
    comptime handler: HandlerFn,
    peer: *connection.Connection,
    now_ms: u64,
) void {
    self.queueOutbound(peer, now_ms);

    while (true) {
        const event = peer.nextEvent(now_ms) catch |err| {
            log.logPeer(self.config, .WARN, "peer event failed: {s}", .{@errorName(err)});

            break;
        } orelse break;

        var ctx = peer.context(now_ms) orelse break;
        ctx.fanout = .{
            .worker = @ptrCast(self),
            .deliver = deliverBroadcast,
        };

        handler(event, &ctx) catch |err| {
            log.logPeer(self.config, .WARN, "handler returned {s}", .{@errorName(err)});
        };
    }

    self.queueOutbound(peer, now_ms);
}

/// Send bytes on every open channel of one peer. False when none took them.
fn sendToPeer(
    peer: *connection.Connection,
    now_ms: u64,
    kind: fanout.Kind,
    bytes: []const u8,
) bool {
    const ctx = peer.context(now_ms) orelse return false;

    var sent = false;
    var index: usize = 0;

    while (ctx.channels.at(index)) |open| : (index += 1) {
        if (!open.isSendable()) continue;

        ctx.channels.sendMessage(
            open.stream_identifier,
            kind,
            bytes,
            now_ms,
        ) catch |err| switch (err) {
            // A full queue costs this member the message, not the room.
            else => continue,
        };

        sent = true;
    }

    return sent;
}

/// Take one handler's message to every other peer of this worker, and count who took it.
///
/// Note:
/// - Each receiver is drained here. The drain order only reaches the peer whose datagram woke
///   the worker, so the message would otherwise wait until the receiver next spoke.
fn deliverBroadcast(
    worker: *anyopaque,
    from: IpAddress,
    now_ms: u64,
    kind: fanout.Kind,
    bytes: []const u8,
) usize {
    const self: *Self = @ptrCast(@alignCast(worker));

    var took: usize = 0;
    var walk = self.peers.iterator();

    while (walk.next()) |peer| {
        if (peer.address.eql(&from)) continue;
        if (!sendToPeer(peer, now_ms, kind, bytes)) continue;

        self.queueOutbound(peer, now_ms);
        took += 1;
    }

    return took;
}

/// Take one peer's media packet to every other peer of this worker.
///
/// Note:
/// - Opened once and sealed once per receiver, because no two peers share a key.
/// - A receiver that cannot take it is skipped, the rest of the room still gets the frame.
fn forwardMedia(self: *Self, from: *connection.Connection) void {
    const opened = from.openedMedia() orelse return;

    var joined = false;
    var walk = self.peers.iterator();

    while (walk.next()) |peer| {
        if (peer.address.eql(&from.address)) continue;
        if (peer.isNewSource(opened.header.ssrc)) joined = true;

        const packet = peer.sealMedia(opened, self.out) orelse continue;

        self.queueDatagram(peer.address, packet);
    }

    // A stream joined partway cannot be decoded until a keyframe arrives, and no browser asks
    // for one on a watcher's behalf.
    if (joined) self.requestKeyframe(from, opened.header.ssrc);
}

/// Carry one receiver's keyframe request to the peer that sends that stream.
///
/// Note:
/// - The receiver's own packet is never relayed: the sender would check it against the wrong
///   key. The request is rebuilt and sealed for the sender.
fn forwardKeyframeRequest(self: *Self, from: *connection.Connection) void {
    const source_ssrc = from.takeKeyframeRequest() orelse return;

    var walk = self.peers.iterator();

    while (walk.next()) |peer| {
        if (peer.address.eql(&from.address)) continue;
        if (!peer.sendsStream(source_ssrc)) continue;

        self.requestKeyframe(peer, source_ssrc);

        return;
    }
}

/// Ask one peer for a fresh keyframe on a stream it sends.
fn requestKeyframe(self: *Self, source: *connection.Connection, source_ssrc: u32) void {
    const request = source.sealKeyframeRequest(source_ssrc, self.out) orelse return;

    self.queueDatagram(source.address, request);
}

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// The peer table, the send batch, or the scratch buffer could not be allocated
    /// E.Q.: error.ZixWebrtc_Table_OutOfMemory, error.ZixUdp_SendBatch_OutOfMemory
    ZixWebrtc_Worker_OutOfMemory,
    /// E.Q.: error.ZixUdp_SendBatch_SendFailed
    ZixWebrtc_Worker_SendFailed,
    /// The config has no TLS context with an ECDSA P-256 key
    ZixWebrtc_Worker_NoSigningKey,
};

/// Build a worker that sends through a raw descriptor, the two Linux models.
///
/// Param:
/// config - ServerConfig (already validated by the server)
/// fd - std.posix.socket_t (bound socket this worker receives and replies on)
///
/// Return:
/// - Self
/// - Error.ZixWebrtc_Worker_OutOfMemory, Error.ZixWebrtc_Worker_NoSigningKey
pub fn initDescriptor(config: ServerConfig, fd: std.posix.socket_t) Error!Self {
    return build(config, fd, null);
}

/// Build a worker that sends through a std.Io socket, the portable model.
///
/// Param:
/// config - ServerConfig (already validated by the server)
/// socket - std.Io.net.Socket (bound socket this worker receives and replies on)
///
/// Return:
/// - Self
/// - Error.ZixWebrtc_Worker_OutOfMemory, Error.ZixWebrtc_Worker_NoSigningKey
pub fn initSocket(config: ServerConfig, socket: std.Io.net.Socket) Error!Self {
    return build(config, socket.handle, .{
        .socket = socket,
        .io = config.io,
    });
}

/// Free the peers and the buffers.
pub fn deinit(self: *Self) void {
    self.peers.deinit();
    self.tx.deinit();
    self.config.allocator.free(self.out);
}

/// Give one datagram to the peer it came from, opening that peer when the address is new.
///
/// Note:
/// - A new address past max_peers is dropped. That peer sees an unanswered check, retries, and
///   gets in once a slot frees.
///
/// Param:
/// handler - comptime HandlerFn
/// address - IpAddress (who sent it)
/// bytes - []const u8 (the datagram, borrowed for this call)
/// now_ms - u64 (monotonic milliseconds)
///
/// Return:
/// - void
pub fn serve(
    self: *Self,
    comptime handler: HandlerFn,
    address: IpAddress,
    bytes: []const u8,
    now_ms: u64,
) void {
    const peer = self.peerAt(address, now_ms) orelse return;

    const outcome = peer.handle(bytes, now_ms) catch |err| {
        log.logPeer(self.config, .WARN, "peer raised {s}", .{@errorName(err)});

        return;
    };

    if (outcome.dead) {
        _ = self.peers.release(address);

        return;
    }

    if (outcome.established) {
        log.logPeer(self.config, .INFO, "peer completed the dtls handshake", .{});
    }

    // Before the handler, so a frame never waits behind what the application produces.
    if (outcome.media) self.forwardMedia(peer);
    if (outcome.keyframe_requested) self.forwardKeyframeRequest(peer);

    self.drainPeer(handler, peer, now_ms);
}

/// Run every due deadline, send what that produced, and drop the finished peers.
///
/// Param:
/// handler - comptime HandlerFn
/// now_ms - u64 (monotonic milliseconds)
///
/// Return:
/// - void
pub fn sweep(self: *Self, comptime handler: HandlerFn, now_ms: u64) void {
    var walk = self.peers.iterator();

    while (walk.next()) |peer| {
        const outcome = peer.tick(now_ms);
        if (outcome.dead) continue;

        self.drainPeer(handler, peer, now_ms);
    }

    const dropped = self.peers.dropDead();

    if (dropped > 0) log.logPeer(
        self.config,
        .WARN,
        "dropped {d} peer(s), {d} still held",
        .{ dropped, self.peers.live },
    );
}

/// Put everything queued on the wire.
///
/// Note:
/// - A failed send drops the batch. Every layer above retransmits what it cannot lose.
pub fn flush(self: *Self) void {
    if (self.tx.count == 0) return;

    self.tx.flush(self.fd) catch |err| switch (err) {
        error.ZixUdp_SendBatch_SendFailed,
        error.ZixUdp_SendBatch_OutOfMemory,
        => {
            log.logPeer(self.config, .WARN, "send batch failed: {s}", .{@errorName(err)});
            self.tx.reset();
        },
    };
}

/// How long the loop may wait for the next datagram: until the soonest deadline of any peer, at
/// most tick_interval_ms.
///
/// Param:
/// now_ms - u64 (monotonic milliseconds)
///
/// Return:
/// - u32 (milliseconds)
pub fn waitMs(self: *Self, now_ms: u64) u32 {
    const soonest = self.peers.earliestDeadline() orelse return self.config.tick_interval_ms;

    if (soonest <= now_ms) return 0;

    return @intCast(@min(soonest - now_ms, @as(u64, self.config.tick_interval_ms)));
}

/// Whether a deadline has passed, so the sweep is owed a pass.
///
/// Param:
/// now_ms - u64 (monotonic milliseconds)
///
/// Return:
/// - bool
pub fn sweepDue(self: *Self, now_ms: u64) bool {
    const soonest = self.peers.earliestDeadline() orelse return false;

    return soonest <= now_ms;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const TestPeer = @import("TestPeer.zig");
const dtls_exporter = @import("tlz").Dtls.exporter;
const feedback = @import("../media/feedback.zig");
const peer_media = @import("../media/peer_media.zig");
const rtcp = @import("../media/rtcp.zig");
const rtp = @import("../media/rtp.zig");
const srtcp = @import("../media/srtcp.zig");
const stream_set = @import("../media/stream_set.zig");
const test_support = @import("test_support.zig");

const TEST_PROFILE: dtls_exporter.SrtpProfile = .SRTP_AES128_CM_HMAC_SHA1_80;

/// A DTLS record header with a body nobody can parse.
const TEST_GARBAGE = [_]u8{ 22, 0xFE, 0xFD, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 1, 2, 3, 4 };

fn testAddress(port: u16) IpAddress {
    return .{ .ip4 = .{
        .bytes = .{ 127, 0, 0, 1 },
        .port = port,
    } };
}

/// A datagram socket on a free port, so the worker has somewhere real to flush.
fn testSocket() !std.Io.net.Socket {
    const local = try IpAddress.parse("127.0.0.1", 0);

    return local.bind(std.testing.io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
}

/// One peer's SRTP keys, different per member so a packet really has to be sealed again.
fn testKeys(seed: u8) dtls_exporter.SrtpKeys {
    return .{
        .client_write_key = @splat(seed),
        .server_write_key = @splat(seed +% 1),
        .client_write_salt = @splat(seed +% 2),
        .server_write_salt = @splat(seed +% 3),
    };
}

/// The browser half of one member: it writes with the client key and reads with the server key.
const TestMember = struct {
    address: IpAddress,
    keys: dtls_exporter.SrtpKeys,
    sending: stream_set.StreamSet,
    receiving: stream_set.StreamSet,
    control_sending: srtcp.Session,
    control_receiving: srtcp.Session,

    fn init(port: u16, seed: u8) !TestMember {
        const keys = testKeys(seed);

        return .{
            .address = testAddress(port),
            .keys = keys,
            .sending = try stream_set.StreamSet.init(
                TEST_PROFILE,
                keys.client_write_key,
                keys.client_write_salt,
            ),
            .receiving = try stream_set.StreamSet.init(
                TEST_PROFILE,
                keys.server_write_key,
                keys.server_write_salt,
            ),
            .control_sending = try srtcp.Session.init(
                TEST_PROFILE,
                keys.client_write_key,
                keys.client_write_salt,
            ),
            .control_receiving = try srtcp.Session.init(
                TEST_PROFILE,
                keys.server_write_key,
                keys.server_write_salt,
            ),
        };
    }

    /// Put this member in the worker's table, already keyed, as a finished handshake would.
    fn join(self: *TestMember, worker: *Self) !void {
        const peer = (try worker.peers.acquire(
            self.address,
            worker.options,
            secrets.draw(std.testing.io).?,
            0,
        )).?;

        peer.media = try peer_media.PeerMedia.init(TEST_PROFILE, self.keys);
    }

    fn send(
        self: *TestMember,
        buffer: []u8,
        ssrc: u32,
        sequence: u16,
        payload: []const u8,
    ) ![]const u8 {
        const written = try rtp.write(buffer, .{
            .payload_type = 96,
            .sequence = sequence,
            .timestamp = 90 * @as(u32, sequence),
            .ssrc = ssrc,
        }, payload);

        return (try self.sending.sessionFor(ssrc)).protect(buffer, written.len);
    }

    fn receive(self: *TestMember, buffer: []u8, packet_len: usize) !rtp.Packet {
        const ssrc = (try rtp.read(buffer[0..packet_len])).header.ssrc;

        return rtp.read(
            try (try self.receiving.sessionFor(ssrc)).unprotect(buffer[0..packet_len]),
        );
    }

    fn askForKeyframe(self: *TestMember, buffer: []u8, media_ssrc: u32) ![]const u8 {
        const written = try feedback.writePictureLoss(buffer, 0x9999_9999, media_ssrc);

        return self.control_sending.protect(buffer, written.len);
    }

    fn receiveControl(self: *TestMember, buffer: []u8, packet_len: usize) ![]const u8 {
        return self.control_receiving.unprotect(buffer[0..packet_len]);
    }
};

/// One queued datagram copied out of the batch, so a test can open it in place.
fn queuedAt(worker: *Self, index: usize, out: []u8) []u8 {
    const iov = worker.tx.iovs[index];
    @memcpy(out[0..iov.len], iov.base[0..iov.len]);

    return out[0..iov.len];
}

/// Carry datagrams between one worker and its dialing peers in memory until nobody has anything
/// left to say.
fn testExchange(
    worker: *Self,
    comptime handler: HandlerFn,
    room: []TestPeer,
    now_ms: u64,
) !void {
    var moved = true;

    while (moved) {
        moved = false;

        for (room, 0..) |*member, i| {
            var buf: [1500]u8 = undefined;
            while (try member.nextOutbound(now_ms, &buf)) |packet| {
                moved = true;
                worker.serve(handler, testAddress(@intCast(5000 + i)), packet, now_ms);
            }
        }

        for (0..worker.tx.count) |i| {
            moved = true;
            const port = address_mod.sockaddr6ToIp(worker.tx.names[i]).getPort();
            const iov = worker.tx.iovs[i];

            try room[port - 5000].handle(iov.base[0..iov.len], now_ms);
        }
        worker.tx.reset();
    }
}

test "zix webrtc dispatch: Worker, a new worker holds nobody and waits the tick interval" {
    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, 9083);
    config.tick_interval_ms = 250;

    const socket = try testSocket();
    defer socket.close(std.testing.io);

    var worker = try Self.initSocket(config, socket);
    defer worker.deinit();

    try std.testing.expectEqual(@as(usize, 0), worker.peers.live);
    try std.testing.expectEqual(@as(u32, 250), worker.waitMs(1_000));
    try std.testing.expect(!worker.sweepDue(1_000));
}

test "zix webrtc dispatch: Worker, a passed deadline means no wait and a due sweep" {
    var tls = try test_support.tlsContext();
    const config = test_support.serverConfig(&tls, 9083);

    const socket = try testSocket();
    defer socket.close(std.testing.io);

    var worker = try Self.initSocket(config, socket);
    defer worker.deinit();

    _ = worker.peerAt(testAddress(5000), 0).?;

    try std.testing.expectEqual(config.tick_interval_ms, worker.waitMs(0));
    try std.testing.expect(!worker.sweepDue(0));

    // The idle deadline of the peer sits at 30 seconds.
    try std.testing.expectEqual(@as(u32, 0), worker.waitMs(30_000));
    try std.testing.expect(worker.sweepDue(30_000));
}

test "zix webrtc dispatch: Worker, a config without a tls context is refused" {
    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, 9083);
    config.tls = null;

    const socket = try testSocket();
    defer socket.close(std.testing.io);

    try std.testing.expectError(
        Error.ZixWebrtc_Worker_NoSigningKey,
        Self.initSocket(config, socket),
    );
}

test "zix webrtc dispatch: Worker, init without memory leaks nothing" {
    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, 9083);

    const socket = try testSocket();
    defer socket.close(std.testing.io);

    for (0..4) |fail_index| {
        var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{
            .fail_index = fail_index,
        });
        config.allocator = failing.allocator();

        try std.testing.expectError(
            Error.ZixWebrtc_Worker_OutOfMemory,
            Self.initSocket(config, socket),
        );
    }
}

test "zix webrtc dispatch: Worker, a connectivity check is answered into the batch" {
    var tls = try test_support.tlsContext();
    const config = test_support.serverConfig(&tls, 9083);

    const socket = try testSocket();
    defer socket.close(std.testing.io);

    var worker = try Self.initSocket(config, socket);
    defer worker.deinit();

    var peer = try TestPeer.init(test_support.PEER_UFRAG);
    defer peer.deinit();

    var send_buf: [1500]u8 = undefined;
    const check = (try peer.nextOutbound(0, &send_buf)).?;

    worker.serve(test_support.noopHandler, testAddress(5000), check, 0);

    try std.testing.expectEqual(@as(usize, 1), worker.peers.live);
    try std.testing.expectEqual(@as(usize, 1), worker.tx.count);
}

test "zix webrtc dispatch: Worker, a malformed datagram opens the peer and queues nothing" {
    var tls = try test_support.tlsContext();
    const config = test_support.serverConfig(&tls, 9083);

    const socket = try testSocket();
    defer socket.close(std.testing.io);

    var worker = try Self.initSocket(config, socket);
    defer worker.deinit();

    worker.serve(test_support.noopHandler, testAddress(5000), &TEST_GARBAGE, 0);

    try std.testing.expectEqual(@as(usize, 1), worker.peers.live);
    try std.testing.expectEqual(@as(usize, 0), worker.tx.count);
}

test "zix webrtc dispatch: Worker, a full table drops a new address" {
    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, 9083);
    config.max_peers = 2;

    const socket = try testSocket();
    defer socket.close(std.testing.io);

    var worker = try Self.initSocket(config, socket);
    defer worker.deinit();

    for (5000..5003) |port| {
        worker.serve(
            test_support.noopHandler,
            testAddress(@intCast(port)),
            &TEST_GARBAGE,
            0,
        );
    }

    try std.testing.expectEqual(@as(usize, 2), worker.peers.live);
    try std.testing.expect(worker.peers.find(testAddress(5000)) != null);
    try std.testing.expect(worker.peers.find(testAddress(5002)) == null);
}

test "zix webrtc dispatch: Worker, a whole session echoes one message" {
    var tls = try test_support.tlsContext();
    const config = test_support.serverConfig(&tls, 9083);

    const socket = try testSocket();
    defer socket.close(std.testing.io);

    var worker = try Self.initSocket(config, socket);
    defer worker.deinit();

    var room = [_]TestPeer{try TestPeer.init(test_support.PEER_UFRAG)};
    defer room[0].deinit();

    try testExchange(&worker, test_support.echoHandler, &room, 0);
    try std.testing.expect(room[0].open);

    try room[0].say("round trip", 0);
    try testExchange(&worker, test_support.echoHandler, &room, 0);

    try std.testing.expectEqualStrings("round trip", room[0].heard());
}

test "zix webrtc dispatch: Worker, a peer with another ufrag never opens a channel" {
    var tls = try test_support.tlsContext();
    const config = test_support.serverConfig(&tls, 9083);

    const socket = try testSocket();
    defer socket.close(std.testing.io);

    var worker = try Self.initSocket(config, socket);
    defer worker.deinit();

    var room = [_]TestPeer{try TestPeer.init("nobody")};
    defer room[0].deinit();

    try testExchange(&worker, test_support.echoHandler, &room, 0);

    try std.testing.expect(!room[0].open);
}

test "zix webrtc dispatch: Worker, accept_any_peer_ice_ufrag takes an unnamed peer" {
    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, 9083);
    config.accept_any_peer_ice_ufrag = true;

    const socket = try testSocket();
    defer socket.close(std.testing.io);

    var worker = try Self.initSocket(config, socket);
    defer worker.deinit();

    var room = [_]TestPeer{try TestPeer.init("nobody")};
    defer room[0].deinit();

    try testExchange(&worker, test_support.echoHandler, &room, 0);

    try std.testing.expect(room[0].open);
}

test "zix webrtc dispatch: Worker, a broadcast reaches the room and skips its sender" {
    var tls = try test_support.tlsContext();
    const config = test_support.serverConfig(&tls, 9083);

    const socket = try testSocket();
    defer socket.close(std.testing.io);

    var worker = try Self.initSocket(config, socket);
    defer worker.deinit();

    var room: [3]TestPeer = undefined;
    for (&room) |*member| member.* = try TestPeer.init(test_support.PEER_UFRAG);
    defer for (&room) |*member| member.deinit();

    try testExchange(&worker, test_support.broadcastHandler, &room, 0);
    for (&room) |*member| try std.testing.expect(member.open);

    try room[0].say("to the room", 0);
    try testExchange(&worker, test_support.broadcastHandler, &room, 0);

    try std.testing.expectEqual(@as(usize, 0), room[0].heard().len);
    try std.testing.expectEqualStrings("to the room", room[1].heard());
    try std.testing.expectEqualStrings("to the room", room[2].heard());
}

test "zix webrtc dispatch: Worker, media reaches the room and not its sender" {
    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, 9083);
    config.carry_media = true;

    const socket = try testSocket();
    defer socket.close(std.testing.io);

    var worker = try Self.initSocket(config, socket);
    defer worker.deinit();

    var sender = try TestMember.init(5000, 0x11);
    var first = try TestMember.init(5001, 0x21);
    var second = try TestMember.init(5002, 0x31);

    try sender.join(&worker);
    try first.join(&worker);
    try second.join(&worker);

    var buffer: [256]u8 = undefined;
    const protected = try sender.send(&buffer, 0x1111_1111, 100, "camera bytes");

    worker.serve(test_support.noopHandler, sender.address, protected, 0);

    // Two members, two sealed copies, nothing back to the one who sent it, and one keyframe
    // request to the sender because both of them were just put on the stream.
    try std.testing.expectEqual(@as(usize, 3), worker.tx.count);

    var went_to_first: [256]u8 = undefined;
    const first_len = queuedAt(&worker, 0, &went_to_first).len;

    var went_to_second: [256]u8 = undefined;
    const second_len = queuedAt(&worker, 1, &went_to_second).len;

    // Different ciphertext each way, and the same payload out of both.
    try std.testing.expect(
        !std.mem.eql(u8, went_to_first[0..first_len], went_to_second[0..second_len]),
    );
    try std.testing.expectEqualStrings(
        "camera bytes",
        (try first.receive(&went_to_first, first_len)).payload,
    );
    try std.testing.expectEqualStrings(
        "camera bytes",
        (try second.receive(&went_to_second, second_len)).payload,
    );

    var went_back: [256]u8 = undefined;
    const request_len = queuedAt(&worker, 2, &went_back).len;

    var walk = try rtcp.begin(try sender.receiveControl(&went_back, request_len));

    try std.testing.expectEqual(
        feedback.PayloadFormat.PLI,
        try feedback.payloadFormat(walk.next().?),
    );

    // And the second packet finds nobody new, so nothing more is asked for.
    worker.tx.reset();

    var again: [256]u8 = undefined;
    worker.serve(
        test_support.noopHandler,
        sender.address,
        try sender.send(&again, 0x1111_1111, 101, "camera bytes"),
        0,
    );

    try std.testing.expectEqual(@as(usize, 2), worker.tx.count);
}

test "zix webrtc dispatch: Worker, media of a peer alone goes nowhere" {
    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, 9083);
    config.carry_media = true;

    const socket = try testSocket();
    defer socket.close(std.testing.io);

    var worker = try Self.initSocket(config, socket);
    defer worker.deinit();

    var sender = try TestMember.init(5000, 0x11);
    try sender.join(&worker);

    var buffer: [256]u8 = undefined;
    const protected = try sender.send(&buffer, 0x1111_1111, 1, "nobody listening");

    worker.serve(test_support.noopHandler, sender.address, protected, 0);

    try std.testing.expectEqual(@as(usize, 0), worker.tx.count);
    try std.testing.expectEqual(@as(usize, 1), worker.peers.live);
}

test "zix webrtc dispatch: Worker, a keyframe request reaches the peer sending that stream" {
    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, 9083);
    config.carry_media = true;

    const socket = try testSocket();
    defer socket.close(std.testing.io);

    var worker = try Self.initSocket(config, socket);
    defer worker.deinit();

    var sender = try TestMember.init(5000, 0x11);
    var receiver = try TestMember.init(5001, 0x21);

    try sender.join(&worker);
    try receiver.join(&worker);

    // One packet first, so the sender is known to be the source of that stream and the receiver
    // has a route to name.
    var buffer: [256]u8 = undefined;
    worker.serve(
        test_support.noopHandler,
        sender.address,
        try sender.send(&buffer, 0x1111_1111, 1, "a frame"),
        0,
    );
    worker.tx.reset();

    var control_buf: [256]u8 = undefined;
    const asked = try receiver.askForKeyframe(&control_buf, 0x1111_1111);

    worker.serve(test_support.noopHandler, receiver.address, asked, 10);

    try std.testing.expectEqual(@as(usize, 1), worker.tx.count);

    var went_out: [256]u8 = undefined;
    const request_len = queuedAt(&worker, 0, &went_out).len;

    const compound = try sender.receiveControl(&went_out, request_len);
    var walk = try rtcp.begin(compound);
    const packet = walk.next().?;

    try std.testing.expectEqual(feedback.PayloadFormat.PLI, try feedback.payloadFormat(packet));
    try std.testing.expectEqual(@as(u32, 0x1111_1111), (try feedback.read(packet)).media_ssrc);
}

test "zix webrtc dispatch: Worker, media without carry_media is dropped" {
    var tls = try test_support.tlsContext();
    const config = test_support.serverConfig(&tls, 9083);

    const socket = try testSocket();
    defer socket.close(std.testing.io);

    var worker = try Self.initSocket(config, socket);
    defer worker.deinit();

    var sender = try TestMember.init(5000, 0x11);
    const listener = try TestMember.init(5001, 0x21);

    // Joined without keys, which is every peer of a server that answers no media.
    _ = (try worker.peers.acquire(
        sender.address,
        worker.options,
        secrets.draw(std.testing.io).?,
        0,
    )).?;
    _ = (try worker.peers.acquire(
        listener.address,
        worker.options,
        secrets.draw(std.testing.io).?,
        0,
    )).?;

    var buffer: [256]u8 = undefined;
    worker.serve(
        test_support.noopHandler,
        sender.address,
        try sender.send(&buffer, 0x1111_1111, 1, "unwanted"),
        0,
    );

    try std.testing.expectEqual(@as(usize, 0), worker.tx.count);
}

test "zix webrtc dispatch: Worker, the sweep lets go of a peer that stopped speaking" {
    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, 9083);
    config.peer_idle_ms = 5_000;

    const socket = try testSocket();
    defer socket.close(std.testing.io);

    var worker = try Self.initSocket(config, socket);
    defer worker.deinit();

    _ = (try worker.peers.acquire(
        testAddress(5000),
        worker.options,
        secrets.draw(std.testing.io).?,
        0,
    )).?;

    worker.sweep(test_support.noopHandler, 4_999);
    try std.testing.expectEqual(@as(usize, 1), worker.peers.live);

    worker.sweep(test_support.noopHandler, 5_000);
    try std.testing.expectEqual(@as(usize, 0), worker.peers.live);
}

