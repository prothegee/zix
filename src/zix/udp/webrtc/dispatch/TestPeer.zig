//! ZIX Webrtc dispatch TestPeer
//!
//! ### file: src/zix/udp/webrtc/dispatch/TestPeer.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A dialing WebRTC peer for the dispatch tests: it checks, handshakes, opens one channel, and
//! keeps the last message it got.
//!
//! ### note:
//!
//! - Test only, and not a client: only the check is sent again, no timer, no certificate check.
//!   The public dialer belongs to the clients tree.
//! - Owns no socket, a test moves the datagrams.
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
const association = @import("../sctp/association.zig");
const clock = @import("../clock.zig");
const datachannel = @import("../datachannel/peer.zig");
const demux = @import("../demux.zig");
const ice_check = @import("../ice/check.zig");
const ice_credentials = @import("../ice/credentials.zig");
const socket_poll = @import("../../../utils/socket/poll.zig");
const stun_message = @import("../stun/message.zig");
const test_support = @import("test_support.zig");

const dtls_client = tlz.Dtls.Client;
const dtls_handshake = tlz.Dtls.handshake;
const dtls_hello = tlz.Dtls.hello;
const dtls_record = tlz.Dtls.record;

// --------------------------------------------------------- //
// Fields:

/// This peer's own ICE ufrag. Borrowed.
ufrag: []const u8,
handshake: dtls_client.State,
/// True once the server answered a connectivity check.
checked: bool = false,
/// Keys of the finished handshake.
secure: ?dtls_client.ClientConnection = null,
/// True once the server Finished was read.
finished: bool = false,
server_hello: [512]u8 = undefined,
server_hello_len: usize = 0,
certificate: [1024]u8 = undefined,
certificate_len: usize = 0,
key_exchange: [512]u8 = undefined,
key_exchange_len: usize = 0,
sctp: ?*association.Association = null,
channels: ?datachannel.Peer = null,
/// The channel this peer opened.
channel: u16 = 0,
/// Whether that channel is usable.
open: bool = false,
/// Datagrams ready to send, oldest first.
queue: [MAX_QUEUED][MAX_DATAGRAM]u8 = undefined,
queue_len: [MAX_QUEUED]usize = @splat(0),
queue_head: usize = 0,
queue_count: usize = 0,
message: [MAX_DATAGRAM]u8 = undefined,
message_len: usize = 0,

const Self = @This();

// --------------------------------------------------------- //
// Private:

const MAX_QUEUED: usize = 16;
const MAX_DATAGRAM: usize = 1500;

/// Turns of roundTrip before it gives up, and how long one turn waits for a reply.
const MAX_ROUNDS: usize = 200;
const POLL_MS: u32 = 25;
const TRANSACTION_ID: [stun_message.TRANSACTION_ID_LEN]u8 = @splat(0x77);

/// Hold one datagram for sending.
fn enqueue(self: *Self, bytes: []const u8) !void {
    if (self.queue_count == MAX_QUEUED) return error.TestQueueFull;

    const slot = (self.queue_head + self.queue_count) % MAX_QUEUED;
    @memcpy(self.queue[slot][0..bytes.len], bytes);
    self.queue_len[slot] = bytes.len;
    self.queue_count += 1;
}

/// Seal one SCTP packet and hold it for sending.
fn enqueueSealed(self: *Self, packet: []const u8) !void {
    var buf: [MAX_DATAGRAM]u8 = undefined;

    try self.enqueue(try self.secure.?.writeAppData(packet, &buf));
}

fn sendCheck(self: *Self) !void {
    var username_buf: [ice_credentials.MAX_USERNAME_LEN]u8 = undefined;
    var buf: [512]u8 = undefined;

    try self.enqueue(try ice_check.writeRequest(&buf, .{
        .transaction_id = TRANSACTION_ID,
        .username = try ice_credentials.writeUsername(
            &username_buf,
            test_support.SERVER_UFRAG,
            self.ufrag,
        ),
        .password = test_support.SERVER_PASSWORD,
        .priority = 1,
        .role = .CONTROLLING,
        .tiebreaker = 1,
        .use_candidate = true,
    }));
}

fn sendHello(self: *Self, cookie: []const u8) !void {
    var buf: [MAX_DATAGRAM]u8 = undefined;

    try self.enqueue(try dtls_client.writeHello(&self.handshake, cookie, &buf));
}

fn onStun(self: *Self, datagram: []const u8) !void {
    const response = try stun_message.parse(datagram);
    if (self.checked or response.class != .SUCCESS_RESPONSE) return;

    self.checked = true;
    try self.sendHello("");
}

/// Copy src into dst and return its length.
fn keep(dst: []u8, src: []const u8) usize {
    @memcpy(dst[0..src.len], src);

    return src.len;
}

/// Take one handshake message. The server fits each one in a single fragment here.
fn onHandshake(self: *Self, fragment: dtls_handshake.Fragment) !void {
    var reassembler: dtls_handshake.Reassembler(1024) = .{};
    try reassembler.accept(fragment);
    const body = reassembler.message() orelse return error.TestFragmentedMessage;

    switch (fragment.header.msg_type) {
        .HELLO_VERIFY_REQUEST => {
            try self.sendHello(try dtls_hello.parseHelloVerifyRequestBody(body));
        },
        .SERVER_HELLO => self.server_hello_len = keep(&self.server_hello, body),
        .CERTIFICATE => self.certificate_len = keep(&self.certificate, body),
        .SERVER_KEY_EXCHANGE => self.key_exchange_len = keep(&self.key_exchange, body),
        .SERVER_HELLO_DONE => try self.finishHandshake(),
        else => {},
    }
}

/// Answer the server flight.
fn finishHandshake(self: *Self) !void {
    var buf: [MAX_DATAGRAM]u8 = undefined;
    const answer = try dtls_client.finish(&self.handshake, .{
        .server_hello = self.server_hello[0..self.server_hello_len],
        .certificate = self.certificate[0..self.certificate_len],
        .key_exchange = self.key_exchange[0..self.key_exchange_len],
        .hello_done = "",
    }, &buf);

    self.secure = answer.connection;
    try self.enqueue(answer.to_send);
}

/// Start the SCTP association over the finished handshake.
fn openAssociation(self: *Self) !void {
    const allocator = std.testing.allocator;

    const sctp = try allocator.create(association.Association);
    errdefer allocator.destroy(sctp);

    sctp.* = try association.Association.init(allocator, .{}, @splat(0x9C), .{
        .tag = 0x55667788,
        .initial_tsn = 5000,
    });

    self.sctp = sctp;
    self.channels = datachannel.Peer.init(allocator, sctp, .{ .role = .DTLS_CLIENT });

    var buf: [MAX_DATAGRAM]u8 = undefined;
    try self.enqueueSealed(try sctp.connect(&buf));
}

/// Take one SCTP packet, and open the channel once the association is up.
fn onSctp(self: *Self, packet: []const u8, now_ms: u64) !void {
    var buf: [MAX_DATAGRAM]u8 = undefined;
    const channels = &self.channels.?;
    const result = try channels.handle(packet, now_ms, &buf);

    if (result.reply) |reply| try self.enqueueSealed(reply);
    if (result.established) {
        self.channel = try channels.openChannel(.{ .label = "test" }, now_ms);
    }

    while (try channels.nextEvent(now_ms)) |event| switch (event) {
        .CHANNEL_OPEN => self.open = true,
        .CHANNEL_CLOSED => self.open = false,
        .MESSAGE => |incoming| self.message_len = keep(&self.message, incoming.payload),
    };
}

fn onDtls(self: *Self, datagram: []const u8, now_ms: u64) !void {
    var records: dtls_record.RecordIterator = .{ .datagram = datagram };

    while (try records.next()) |record| {
        const header = try dtls_record.parseHeader(record);

        if (header.epoch == 0) {
            if (header.content_type != .HANDSHAKE) continue;

            var fragments: dtls_handshake.FragmentIterator = .{
                .body = try dtls_record.plaintextFragment(record),
            };
            while (try fragments.next()) |fragment| try self.onHandshake(fragment);

            continue;
        }

        var plain_buf: [MAX_DATAGRAM]u8 = undefined;
        const plain = (try self.secure.?.readRecord(record, &plain_buf)) orelse continue;

        if (self.finished) {
            try self.onSctp(plain, now_ms);
        } else if (dtls_client.serverFinishedVerifyData(plain) != null) {
            self.finished = true;
            try self.openAssociation();
        }
    }
}

// --------------------------------------------------------- //
// Public:

/// Build a peer with its first connectivity check queued.
pub fn init(ufrag: []const u8) !Self {
    var self: Self = .{
        .ufrag = ufrag,
        .handshake = dtls_client.start(.{
            .client_random = @splat(0x11),
            .client_eph_secret = @splat(0x44),
        }),
    };
    try self.sendCheck();

    return self;
}

pub fn deinit(self: *Self) void {
    if (self.channels) |*channels| channels.deinit();

    if (self.sctp) |sctp| {
        sctp.deinit();
        std.testing.allocator.destroy(sctp);
    }
}

/// Take one datagram from the server.
pub fn handle(self: *Self, datagram: []const u8, now_ms: u64) !void {
    switch (demux.classify(datagram)) {
        .STUN => try self.onStun(datagram),
        .DTLS => try self.onDtls(datagram, now_ms),
        else => {},
    }
}

/// The next datagram to send, null when there is none.
pub fn nextOutbound(self: *Self, now_ms: u64, out: []u8) !?[]const u8 {
    if (self.queue_count > 0) {
        const len = self.queue_len[self.queue_head];
        @memcpy(out[0..len], self.queue[self.queue_head][0..len]);
        self.queue_head = (self.queue_head + 1) % MAX_QUEUED;
        self.queue_count -= 1;

        return out[0..len];
    }

    if (self.channels) |*channels| {
        var buf: [MAX_DATAGRAM]u8 = undefined;
        const packet = (try channels.nextOutbound(now_ms, &buf)) orelse return null;

        return try self.secure.?.writeAppData(packet, out);
    }

    return null;
}

/// Send one text message on the open channel.
pub fn say(self: *Self, text: []const u8, now_ms: u64) !void {
    try self.channels.?.sendMessage(self.channel, .STRING, text, now_ms);
}

/// The last message that came in, empty until there is one.
pub fn heard(self: *const Self) []const u8 {
    return self.message[0..self.message_len];
}

/// Drive this peer over a real socket until text comes back from server, or rounds run out.
///
/// Param:
/// server_port - u16 (a server on 127.0.0.1 running the echo handler)
/// text - []const u8 (sent once the channel opens)
pub fn roundTrip(self: *Self, server_port: u16, text: []const u8) !void {
    const io = std.testing.io;
    const local = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    const socket = try local.bind(io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
    defer socket.close(io);

    const server = try std.Io.net.IpAddress.parse("127.0.0.1", server_port);
    var said = false;
    var buf: [MAX_DATAGRAM]u8 = undefined;

    for (0..MAX_ROUNDS) |_| {
        if (self.message_len > 0) return;

        if (self.open and !said) {
            try self.say(text, clock.nowMs(io));
            said = true;
        }

        while (try self.nextOutbound(clock.nowMs(io), &buf)) |packet| {
            try socket.send(io, &server, packet);
        }

        if (!try socket_poll.waitReady(socket.handle, socket_poll.READABLE, POLL_MS)) {
            // The server may not be bound yet, so an unanswered check goes out again.
            if (!self.checked) try self.sendCheck();

            continue;
        }

        const received = try socket.receive(io, &buf);
        try self.handle(received.data, clock.nowMs(io));
    }

    return error.TestNoEcho;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc dispatch: TestPeer, the first datagram is a connectivity check" {
    var peer = try Self.init(test_support.PEER_UFRAG);
    defer peer.deinit();

    var buf: [MAX_DATAGRAM]u8 = undefined;
    const first = (try peer.nextOutbound(0, &buf)).?;

    try std.testing.expectEqual(demux.Kind.STUN, demux.classify(first));
    try std.testing.expect(try peer.nextOutbound(0, &buf) == null);
}

test "zix webrtc dispatch: TestPeer, a full queue is an error" {
    var peer = try Self.init(test_support.PEER_UFRAG);
    defer peer.deinit();

    for (1..MAX_QUEUED) |_| try peer.enqueue("packet");

    try std.testing.expectError(error.TestQueueFull, peer.enqueue("packet"));
}

