//! ZIX Http3 quic Connection
//!
//! ### file: src/zix/udp/http3/quic/Connection.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The state one QUIC connection owns: Initial, Handshake, and 1-RTT keys,
//! recovery, flow credit, the control stream, send streams, and the sent-range
//! log.
//!
//! ### note:
//!
//! Every connection is allocated eagerly per worker, so each embedded array
//! (send streams, sent ranges, payload copy) is paid max_connections times per
//! worker.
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
const crypto = @import("crypto.zig");
const quic_tls = @import("quic_tls.zig");
const recovery = @import("recovery.zig");
const flow = @import("flow.zig");
const close = @import("close.zig");
const keyschedule = @import("keyschedule.zig");
const transport_params = @import("transport_params.zig");
const ConnId = @import("ConnId.zig");
const HandshakeFlight = @import("HandshakeFlight.zig");
const SendStream = @import("SendStream.zig");
const ReplyPool = @import("ReplyPool.zig");
const SentRange = @import("SentRange.zig");
const SentRangeInfo = @import("SentRangeInfo.zig");
const AckTracker = @import("AckTracker.zig");
const Maintenance = @import("Maintenance.zig");
const ControlStream = @import("../h3/ControlStream.zig");
const Space = @import("space.zig").Space;
const static = @import("../static.zig");

// --------------------------------------------------------- //
// Fields:

/// The client's Destination Connection ID, the table key.
dcid: ConnId,
/// Initial packet keys, client direction (RFC 9001 5.2).
initial_client: crypto.AesKeys,
/// Initial packet keys, server direction.
initial_server: crypto.AesKeys,
/// When the Initial keys may be dropped.
initial_keys: quic_tls.InitialKeys = .{
    .role = .server,
},
/// 0-RTT acceptance policy.
zero_rtt: quic_tls.ZeroRttPolicy = quic_tls.DEFAULT_ZERO_RTT,
/// RTT estimator (RFC 9002 5).
rtt: recovery.RttEstimator = .{},
/// Congestion controller (RFC 9002 7).
cc: recovery.CongestionController,
/// The 3x budget before address validation (RFC 9000 8.1).
anti_amplification: close.AntiAmplification = .{},
/// Connection close state (RFC 9000 10).
close_state: close.CloseState = .open,
/// The HTTP/3 control stream rules.
control: ControlStream = .{},
/// Initial-level CRYPTO reassembly.
crypto_initial: quic_tls.CryptoStream = .{},
/// True once the ServerHello Initial went out.
server_hello_sent: bool = false,
/// Our Source Connection ID.
our_scid: ConnId = .{},
/// The X25519 shared secret.
handshake_shared: [32]u8 = undefined,
/// True once the Handshake keys and transcript are set.
handshake_ready: bool = false,
/// Handshake packet keys.
hs_keys: keyschedule.HandshakeKeys = undefined,
/// The ServerHello and the Handshake flight, until the client has them.
flight: HandshakeFlight = .{},
/// The TLS transcript through ServerHello.
handshake_transcript: tlz.key_schedule.Transcript = undefined,
/// True once the 1-RTT keys are set.
app_ready: bool = false,
/// 1-RTT packet keys.
app_keys: keyschedule.AppKeys = undefined,
/// The client's Source Connection ID.
peer_scid: ConnId = .{},
/// The next 1-RTT packet number.
app_pn: u32 = 0,
/// Received client 1-RTT packet numbers, for honest ACK ranges.
ack: AckTracker = .{},
/// True once the first 1-RTT response (SETTINGS, HANDSHAKE_DONE) went out.
first_response_sent: bool = false,
/// The latest decrypted 1-RTT payload, walked for every request stream.
app_payload_buf: [APP_PAYLOAD_BUF]u8 = undefined,
/// Bytes of `app_payload_buf` in use.
app_payload_len: usize = 0,
/// Scratch for a Huffman coded :path, expanded per request.
path_scratch: [PATH_SCRATCH]u8 = undefined,
/// The client's initial_max_stream_data (RFC 9000 4.1). 0 before the parse.
client_max_stream_data: u64 = 0,
/// The client's initial_max_data. 0 before the parse.
client_max_data: u64 = 0,
/// The client's max_udp_payload_size, the QUIC minimum before the parse.
client_max_udp_payload: u64 = transport_params.MIN_UDP_PAYLOAD_SIZE,
/// Stream bytes sent, against client_max_data.
conn_data_sent: u64 = 0,
/// Cumulative MAX_STREAMS granted, 0 before the first request.
bidi_streams_granted: u64 = 0,
/// The most request streams the client opened.
bidi_stream_high_water: u64 = 0,
/// Cumulative MAX_DATA granted, 0 before the first packet.
data_granted: u64 = 0,
/// Client stream bytes received.
data_consumed: u64 = 0,
/// Large responses still being sent across packets.
send_streams: [MAX_SEND_STREAMS]SendStream = @splat(.{}),
/// Slots of `send_streams` a walk must look at, the last one in use plus one.
send_streams_end: usize = 0,
/// The client's ack_delay_exponent (RFC 9000 18.2), 3 by default.
ack_delay_exponent: u6 = 3,
/// Every sent 1-RTT packet that carried a stream range, a ring.
sent_ranges: [MAX_SENT_RANGES]SentRange = @splat(.{}),
/// The worker's held packet copies, null keeps coalesced packets untracked.
replies: ?*ReplyPool = null,
/// The next ring slot.
sent_ranges_cursor: usize = 0,
/// Stream bytes sent and not yet acknowledged, bounded by the window.
bytes_in_flight: u64 = 0,
/// Monotonic time of the latest datagram, for the idle sweep.
last_activity_us: u64 = 0,
/// The peer address as of the latest datagram, for a timer retransmit.
peer_addr: std.posix.sockaddr.in6 = std.mem.zeroes(std.posix.sockaddr.in6),
/// Consecutive Probe Timeouts without an ACK (RFC 9002 6.2.1).
pto_backoff: u6 = 0,

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// Decrypted 1-RTT payload copy per connection: caps request bytes per datagram.
const APP_PAYLOAD_BUF: usize = 2048;

/// Huffman decoded :path scratch per connection: caps the decoded path length.
const PATH_SCRATCH: usize = 1024;

/// Drop an in-flight entry from both in-flight tallies. With `rewind`, the
/// stream is rewound so the pump resends the range, and a coalesced packet is
/// marked lost so it goes out again. Without it the held copy is given back.
fn dropInFlight(self: *Self, entry: *SentRange, rewind: bool) void {
    entry.in_flight = false;
    self.bytes_in_flight -|= entry.length;

    if (entry.reply_slot != null) {
        if (rewind) entry.lost = true else self.releaseReply(entry);

        return;
    }

    const stream = self.findSendStream(entry.stream_id) orelse return;
    stream.unacked -|= entry.length;
    if (rewind and entry.offset < stream.sent) stream.sent = entry.offset;
}

/// Give the held copy of a coalesced packet back.
fn releaseReply(self: *Self, entry: *SentRange) void {
    const slot = entry.reply_slot orelse return;
    entry.reply_slot = null;
    entry.lost = false;

    if (self.replies) |pool| pool.release(slot);
}

/// The smoothed RTT, the RFC 9002 initial value before the first sample.
fn smoothedRtt(self: *const Self) u64 {
    return if (self.rtt.has_sample) self.rtt.smoothed_rtt else recovery.INITIAL_RTT_US;
}

/// The Probe Timeout before backoff (RFC 9002 6.2.1).
fn basePto(self: *const Self) u64 {
    const rttvar = if (self.rtt.has_sample) self.rtt.rttvar else recovery.INITIAL_RTT_US / 2;

    return recovery.computePto(self.smoothedRtt(), rttvar, recovery.DEFAULT_MAX_ACK_DELAY_US);
}

// --------------------------------------------------------- //
// Public:

/// The most concurrent multi-packet response streams one connection tracks.
/// Embedded in every eagerly allocated connection, so each slot is paid many
/// times over.
pub const MAX_SEND_STREAMS = 128;

/// The sent-range ring size, the ceiling of the in-flight window. Once full the
/// pump waits for an ACK. 128 at 1200 bytes is 153.6 KiB in flight.
pub const MAX_SENT_RANGES = 128;

/// Cap on the Probe Timeout backoff shift (RFC 9002 6.2.1), 64x the base PTO.
/// Not an eviction threshold: loss is not a gone peer.
pub const MAX_PTO_BACKOFF: u6 = 6;

/// Start a server connection from the client's Destination Connection ID:
/// derive the Initial keys (RFC 9001 5.2) and the initial congestion window.
///
/// Param:
/// dcid - []const u8 (the client's DCID from its first Initial)
/// max_datagram_size - u64 (the path MTU estimate)
/// initial_window_packets - usize (config.initial_window_packets)
///
/// Return:
/// - Self
pub fn init(dcid: []const u8, max_datagram_size: u64, initial_window_packets: usize) Self {
    const secrets = crypto.initialSecrets(dcid);
    const initial_window = @as(u64, @intCast(initial_window_packets)) *| max_datagram_size;

    return .{
        .dcid = ConnId.fromSlice(dcid),
        .initial_client = crypto.AesKeys.fromSecret(secrets.client),
        .initial_server = crypto.AesKeys.fromSecret(secrets.server),
        .cc = recovery.CongestionController.init(max_datagram_size, initial_window),
    };
}

/// The 1-RTT datagram size for this client: the smallest of the config, the
/// client's max_udp_payload_size, and the ceiling, at least the QUIC minimum.
///
/// Param:
/// config_max - u64 (config.max_datagram_size)
/// ceiling - u64 (the compile-time send ceiling)
///
/// Return:
/// - u64 (the datagram size)
pub fn sendDatagramSize(self: *const Self, config_max: u64, ceiling: u64) u64 {
    const allowed = @min(config_max, @min(self.client_max_udp_payload, ceiling));

    return @max(transport_params.MIN_UDP_PAYLOAD_SIZE, allowed);
}

/// Whether `bytes` more may go out before the address is validated (RFC 9000
/// 8.1).
///
/// Param:
/// bytes - u64 (bytes to send)
///
/// Return:
/// - bool
pub fn maySend(self: *const Self, bytes: u64) bool {
    return self.anti_amplification.maySend(bytes);
}

/// The part of `send_streams` that may hold an active stream. A connection with
/// small responses only walks none.
///
/// Return:
/// - []SendStream (check `active` on each)
pub fn sendStreams(self: *Self) []SendStream {
    return self.send_streams[0..self.send_streams_end];
}

/// The tracked send stream for `stream_id`.
///
/// Param:
/// stream_id - u64 (the stream)
///
/// Return:
/// - ?*SendStream (null when none is tracked)
pub fn findSendStream(self: *Self, stream_id: u64) ?*SendStream {
    for (self.sendStreams()) |*stream| {
        if (stream.active and stream.stream_id == stream_id) return stream;
    }

    return null;
}

/// A send stream slot for `stream_id`: the tracked one, else a free one.
///
/// Param:
/// stream_id - u64 (the stream)
///
/// Return:
/// - ?*SendStream (null when every slot is busy)
pub fn reserveSendStream(self: *Self, stream_id: u64) ?*SendStream {
    if (self.findSendStream(stream_id)) |stream| return stream;

    for (&self.send_streams, 1..) |*stream, end| {
        if (stream.active) continue;

        self.send_streams_end = @max(self.send_streams_end, end);

        return stream;
    }

    return null;
}

/// Hand back the static cache pin a retired send stream held.
///
/// Note:
/// - Idempotent: the slot is cleared, a stream can retire down two paths.
/// - Only where the stream is provably done, the pump reads `body` until then.
///
/// Param:
/// stream - *SendStream (the retired stream)
///
/// Return:
/// - void
pub fn releaseStaticPin(self: *Self, stream: *SendStream) void {
    _ = self;

    const slot = stream.static_slot orelse return;
    stream.static_slot = null;

    static.releasePin(slot);
}

/// Release every static pin the connection still holds, when it is dropped.
///
/// Return:
/// - void
pub fn releaseAllStaticPins(self: *Self) void {
    for (&self.send_streams) |*stream| {
        if (stream.static_slot != null) self.releaseStaticPin(stream);
    }
}

/// Give back every held packet copy, when the connection is dropped.
///
/// Return:
/// - void
pub fn releaseAllReplies(self: *Self) void {
    for (&self.sent_ranges) |*entry| self.releaseReply(entry);

    self.endFlight();
}

/// Give the handshake flight back, once the client has all of it.
///
/// Return:
/// - void
pub fn endFlight(self: *Self) void {
    if (self.flight.len == 0) return;

    if (self.replies) |pool| self.flight.releaseAll(pool);
}

/// Apply an ACK of the Initial or Handshake space (RFC 9002 5.1).
///
/// Param:
/// space - Space (initial or handshake)
/// ack - flow.Ack (the parsed ACK frame)
/// now_us - u64 (monotonic time)
///
/// Return:
/// - void
pub fn onHandshakeAck(self: *Self, space: Space, ack: flow.Ack, now_us: u64) void {
    const pool = self.replies orelse return;
    const sample = self.flight.onAck(pool, space, ack, now_us) orelse return;

    // The peer does not delay these ACKs on purpose, so no ack_delay counts.
    self.rtt.onSample(sample, 0, recovery.DEFAULT_MAX_ACK_DELAY_US, false);
}

/// Whether a handshake packet must go out again by now (RFC 9002 6.2).
///
/// Note:
/// - The timeout includes the client ACK delay, or a client busy with the
///   certificate check gets the flight twice.
///
/// Param:
/// now_us - u64 (monotonic time)
///
/// Return:
/// - bool
pub fn flightDue(self: *Self, now_us: u64) bool {
    if (self.flight.len == 0) return false;

    return self.flight.onTimer(now_us, self.smoothedRtt(), self.basePto());
}

/// Move the ring cursor to a free slot, so the next record overwrites nothing
/// still tracked.
///
/// Note:
/// - Without room the caller waits: an overwritten range is never resent.
///
/// Return:
/// - bool (false when every slot is still tracked)
pub fn hasRangeRoom(self: *Self) bool {
    for (0..MAX_SENT_RANGES) |_| {
        if (!self.sent_ranges[self.sent_ranges_cursor % MAX_SENT_RANGES].busy()) return true;

        self.sent_ranges_cursor +%= 1;
    }

    return false;
}

/// Record that a sent 1-RTT packet carried `info`, for loss detection (RFC
/// 9002 6.1).
///
/// Note:
/// - Overwriting a live ring slot drops it from loss tracking, so its bytes
///   leave both in-flight tallies, or the stream's unacked would leak. The pump
///   asks hasRangeRoom first, so it never happens to a range it sends.
///
/// Param:
/// packet_number - u64 (the 1-RTT packet number)
/// send_time_us - u64 (recovery.nowUs() at send)
/// info - SentRangeInfo (the stream range)
///
/// Return:
/// - void
pub fn recordSentRange(
    self: *Self,
    packet_number: u64,
    send_time_us: u64,
    info: SentRangeInfo,
) void {
    const slot = &self.sent_ranges[self.sent_ranges_cursor % MAX_SENT_RANGES];
    if (slot.in_flight) self.dropInFlight(slot, false);
    self.releaseReply(slot);

    slot.* = .{
        .packet_number = packet_number,
        .send_time_us = send_time_us,
        .stream_id = info.stream_id,
        .offset = info.offset,
        .length = info.length,
        .in_flight = true,
    };
    self.sent_ranges_cursor +%= 1;
    self.bytes_in_flight += info.length;
}

/// Record a sent coalesced packet with the copy held in `reply_slot`.
///
/// Param:
/// entry - *SentRange (a free ring slot, or the lost entry being sent again)
/// packet_number - u64 (the 1-RTT packet number)
/// send_time_us - u64 (recovery.nowUs() at send)
/// reply_slot - u16 (the held copy)
/// length - u32 (the payload bytes)
///
/// Return:
/// - void
pub fn recordReply(
    self: *Self,
    entry: *SentRange,
    packet_number: u64,
    send_time_us: u64,
    reply_slot: u16,
    length: u32,
) void {
    entry.* = .{
        .packet_number = packet_number,
        .send_time_us = send_time_us,
        .length = length,
        .in_flight = true,
        .reply_slot = reply_slot,
    };
    self.bytes_in_flight += length;
}

/// Apply a client ACK frame (RFC 9000 19.3): sample RTT, retire acknowledged
/// ranges, rewind streams whose ranges are lost (RFC 9002 6.1), and retire a
/// stream once it is fully sent and fully acknowledged.
///
/// Param:
/// ack - flow.Ack (the parsed ACK frame)
/// now_us - u64 (same timebase as recordSentRange)
///
/// Return:
/// - void
pub fn onAckFrame(self: *Self, ack: flow.Ack, now_us: u64) void {
    for (&self.sent_ranges) |*entry| {
        if (entry.in_flight and entry.packet_number == ack.largest) {
            const latest_rtt = now_us -| entry.send_time_us;
            self.rtt.onSample(
                latest_rtt,
                ack.delay_us,
                recovery.DEFAULT_MAX_ACK_DELAY_US,
                self.app_ready,
            );
            break;
        }
    }

    var acked_bytes: u64 = 0;
    for (&self.sent_ranges) |*entry| {
        if (!entry.in_flight) continue;

        for (ack.ranges[0..ack.range_len]) |range| {
            const inside =
                entry.packet_number >= range.smallest and
                entry.packet_number <= range.largest;
            if (inside) {
                acked_bytes += entry.length;
                self.dropInFlight(entry, false);
                break;
            }
        }
    }
    if (acked_bytes > 0) {
        self.cc.onAckedBytes(acked_bytes);
        self.pto_backoff = 0;
    }

    const smoothed = self.smoothedRtt();
    var lost_any = false;
    for (&self.sent_ranges) |*entry| {
        if (!entry.in_flight) continue;

        const time_since_sent = now_us -| entry.send_time_us;
        const lost = recovery.packetLost(
            entry.packet_number,
            ack.largest,
            time_since_sent,
            smoothed,
            smoothed,
        );
        if (!lost) continue;

        self.dropInFlight(entry, true);
        lost_any = true;
    }
    if (lost_any) self.cc.onCongestionEvent();

    for (self.sendStreams()) |*stream| {
        const retire =
            stream.active and
            stream.unacked == 0 and
            stream.content_len > 0 and
            stream.sent >= stream.content_len;
        if (retire) {
            stream.active = false;
            self.releaseStaticPin(stream);
        }
    }

    while (self.send_streams_end > 0) : (self.send_streams_end -= 1) {
        if (self.send_streams[self.send_streams_end - 1].active) break;
    }
}

/// Time-driven maintenance (RFC 9002 6.2) for when no ACK arrives: a Probe
/// Timeout rewinds every outstanding range for the pump to resend, and a closed
/// or silent peer is reported idle.
///
/// Note:
/// - A PTO is not a congestion signal and never shrinks the window.
/// - Loss never evicts: only CONNECTION_CLOSE or the idle limit does.
///
/// Param:
/// now_us - u64 (monotonic time)
/// max_idle_us - u64 (config.max_idle_ms in microseconds)
///
/// Return:
/// - Maintenance (resend: pump the connection, idle: remove it)
pub fn onMaintenance(self: *Self, now_us: u64, max_idle_us: u64) Maintenance {
    const gone = self.close_state == .draining or self.close_state == .closed;
    if (gone or now_us -| self.last_activity_us >= max_idle_us) {
        return .{
            .idle = true,
        };
    }

    var oldest_send: ?u64 = null;
    var unsent_loss = false;
    for (&self.sent_ranges) |*entry| {
        if (entry.lost) unsent_loss = true;
        if (!entry.in_flight) continue;
        if (oldest_send == null or entry.send_time_us < oldest_send.?) {
            oldest_send = entry.send_time_us;
        }
    }
    if (unsent_loss) return .{
        .resend = true,
    };

    const oldest = oldest_send orelse return .{};

    const pto = recovery.ptoWithBackoff(self.basePto(), self.pto_backoff);
    if (now_us -| oldest < pto) return .{};

    var resend = false;
    for (&self.sent_ranges) |*entry| {
        if (!entry.in_flight) continue;

        self.dropInFlight(entry, true);
        resend = true;
    }
    if (self.pto_backoff < MAX_PTO_BACKOFF) self.pto_backoff += 1;

    return .{
        .resend = resend,
    };
}

/// Track the client's highest request stream and tell whether half of the granted
/// credit is spent. The common packet stops here.
///
/// Param:
/// highest_bidi_id - ?u64 (largest client bidi stream ID of the packet, null when none)
/// window - u64 (concurrent streams granted)
///
/// Return:
/// - bool (true when replenishBidiStreams may grant more)
pub fn bidiCreditLow(self: *Self, highest_bidi_id: ?u64, window: u64) bool {
    if (highest_bidi_id) |highest| {
        self.bidi_stream_high_water = @max(self.bidi_stream_high_water, highest / 4 + 1);
    }
    if (self.bidi_streams_granted == 0) self.bidi_streams_granted = window;

    return self.bidi_stream_high_water + window / 2 >= self.bidi_streams_granted;
}

/// Track the client's highest request stream and extend its bidi stream credit
/// before the allowance runs out (RFC 9000 4.6, 19.11).
///
/// Note:
/// - A stream still being answered or assembled holds its credit, so the client
///   never has more than `window` requests open and each finds a send slot.
///
/// Param:
/// highest_bidi_id - ?u64 (largest client bidi stream ID of the packet, null when none)
/// window - u64 (concurrent streams granted, at most MAX_SEND_STREAMS)
/// assembling - u64 (request streams of this connection not complete yet)
///
/// Return:
/// - ?u64 (the new cumulative MAX_STREAMS, null while the grant has room)
pub fn replenishBidiStreams(
    self: *Self,
    highest_bidi_id: ?u64,
    window: u64,
    assembling: u64,
) ?u64 {
    if (!self.bidiCreditLow(highest_bidi_id, window)) return null;

    var unfinished = assembling;
    for (self.sendStreams()) |*stream| unfinished += @intFromBool(stream.active);

    const finished = self.bidi_stream_high_water -| unfinished;
    const target = finished + window;
    if (target < self.bidi_streams_granted + @max(1, window / 2)) return null;

    self.bidi_streams_granted = target;

    return self.bidi_streams_granted;
}

/// Track the client's connection-wide bytes and extend its MAX_DATA credit
/// before the budget runs out (RFC 9000 4.1, 19.9).
///
/// Note:
/// - A retransmission may count twice, which only grants early, never late.
///
/// Param:
/// bytes_received - u64 (STREAM payload bytes of the packet, all streams)
/// window - u64 (credit kept ahead, flight.INITIAL_MAX_DATA)
///
/// Return:
/// - ?u64 (the new cumulative MAX_DATA, null while the grant has room)
pub fn replenishMaxData(self: *Self, bytes_received: u64, window: u64) ?u64 {
    self.data_consumed +|= bytes_received;
    if (self.data_granted == 0) self.data_granted = window;
    if (self.data_consumed + window / 2 < self.data_granted) return null;

    self.data_granted = self.data_consumed +| window;

    return self.data_granted;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const TEST_DCID = [_]u8{ 0x83, 0x94, 0xc8, 0xf0, 0x3e, 0x51, 0x57, 0x08 };

fn testConn() Self {
    return init(&TEST_DCID, 1200, 10);
}

fn testAck(largest: u64, smallest: u64) flow.Ack {
    var ranges: [16]flow.Range = undefined;
    ranges[0] = .{
        .smallest = smallest,
        .largest = largest,
    };

    return .{
        .largest = largest,
        .delay_us = 0,
        .ranges = ranges,
        .range_len = 1,
        .ecn = null,
        .consumed = 0,
    };
}

fn testRange(stream_id: u64, offset: usize, length: u32) SentRangeInfo {
    return .{
        .stream_id = stream_id,
        .offset = offset,
        .length = length,
    };
}

/// Reserve stream 4 with `content_len`, `sent`, and `unacked`.
fn testStream(conn: *Self, content_len: usize, sent: usize, unacked: usize) *SendStream {
    const slot = conn.reserveSendStream(4).?;
    slot.* = .{
        .active = true,
        .stream_id = 4,
        .content_len = content_len,
        .sent = sent,
        .stream_limit = 10_000_000,
        .unacked = unacked,
    };

    return slot;
}

test "zix http3 quic: Connection, init derives the RFC 9001 A.1 client key" {
    var conn = testConn();
    const key = [_]u8{
        0x1f, 0x36, 0x96, 0x13, 0xdd, 0x76, 0xd5, 0x46,
        0x77, 0x30, 0xef, 0xcb, 0xe3, 0xb1, 0xa2, 0x2d,
    };

    try std.testing.expectEqualSlices(u8, &key, &conn.initial_client.key);
    try std.testing.expectEqualSlices(u8, &TEST_DCID, conn.dcid.slice());
    try std.testing.expectEqual(@as(u64, 12_000), conn.cc.congestion_window);
    try std.testing.expect(conn.close_state == .open);
    try std.testing.expect(conn.initial_keys.maySendInitial());
}

test "zix http3 quic: Connection, the 3x cap applies before validation" {
    var conn = testConn();
    conn.anti_amplification.onReceive(1200);

    try std.testing.expect(conn.maySend(3600));
    try std.testing.expect(!conn.maySend(3601));
}

test "zix http3 quic: Connection, a huge initial window saturates" {
    const conn = init(&TEST_DCID, 1200, std.math.maxInt(usize));

    try std.testing.expectEqual(std.math.maxInt(u64), conn.cc.congestion_window);
}

test "zix http3 quic: Connection, sendDatagramSize takes the smallest limit" {
    var conn = testConn();
    try std.testing.expectEqual(@as(u64, 1200), conn.sendDatagramSize(8192, 16 * 1024));

    conn.client_max_udp_payload = 8192;
    try std.testing.expectEqual(@as(u64, 8192), conn.sendDatagramSize(8192, 16 * 1024));
    try std.testing.expectEqual(@as(u64, 8192), conn.sendDatagramSize(65527, 16 * 1024));

    conn.client_max_udp_payload = 65527;
    try std.testing.expectEqual(@as(u64, 4096), conn.sendDatagramSize(4096, 16 * 1024));
    try std.testing.expectEqual(@as(u64, 16 * 1024), conn.sendDatagramSize(65527, 16 * 1024));
}

test "zix http3 quic: Connection, sendDatagramSize never goes below 1200" {
    var conn = testConn();
    conn.client_max_udp_payload = 100;

    try std.testing.expectEqual(@as(u64, 1200), conn.sendDatagramSize(500, 16 * 1024));
}

test "zix http3 quic: Connection, reserveSendStream reports full past MAX_SEND_STREAMS" {
    var conn = testConn();
    for (0..MAX_SEND_STREAMS) |entry| {
        const stream_id: u64 = @intCast(entry * 4);
        const slot = conn.reserveSendStream(stream_id) orelse return error.TestUnexpectedResult;
        slot.* = .{
            .active = true,
            .stream_id = stream_id,
        };
    }

    try std.testing.expect(conn.reserveSendStream(MAX_SEND_STREAMS * 4) == null);
    try std.testing.expect(conn.findSendStream(0) != null);
    try std.testing.expect(conn.findSendStream((MAX_SEND_STREAMS - 1) * 4) != null);
}

test "zix http3 quic: Connection, reserveSendStream returns the tracked slot" {
    var conn = testConn();
    const first = testStream(&conn, 100, 0, 0);

    try std.testing.expectEqual(first, conn.reserveSendStream(4).?);
}

test "zix http3 quic: Connection, replenishBidiStreams keeps the grant ahead" {
    var conn = testConn();
    const window: u64 = 128;

    try std.testing.expect(conn.replenishBidiStreams(0, window, 0) == null);
    try std.testing.expectEqual(@as(u64, 128), conn.bidi_streams_granted);
    try std.testing.expectEqual(@as(u64, 192), conn.replenishBidiStreams(4 * 63, window, 0).?);
    try std.testing.expectEqual(@as(u64, 256), conn.replenishBidiStreams(4 * 127, window, 0).?);
    try std.testing.expectEqual(@as(u64, 384), conn.replenishBidiStreams(4 * 255, window, 0).?);
    try std.testing.expect(conn.replenishBidiStreams(0, window, 0) == null);
    try std.testing.expectEqual(@as(u64, 384), conn.bidi_streams_granted);
}

test "zix http3 quic: Connection, a stream being answered holds its credit" {
    var conn = testConn();
    const window: u64 = 4;
    for (0..4) |index| {
        const slot = conn.reserveSendStream(index * 4).?;
        slot.* = .{
            .active = true,
            .stream_id = index * 4,
        };
    }
    try std.testing.expect(conn.replenishBidiStreams(12, window, 0) == null);
    try std.testing.expectEqual(@as(u64, 4), conn.bidi_streams_granted);

    conn.send_streams[0].active = false;
    conn.send_streams[1].active = false;

    try std.testing.expectEqual(@as(u64, 6), conn.replenishBidiStreams(null, window, 0).?);
}

test "zix http3 quic: Connection, a stream being assembled holds its credit" {
    var conn = testConn();

    try std.testing.expect(conn.replenishBidiStreams(4, 2, 2) == null);
    try std.testing.expectEqual(@as(u64, 4), conn.replenishBidiStreams(null, 2, 0).?);
}

test "zix http3 quic: Connection, sendStreams shrinks once the last stream retires" {
    var conn = testConn();
    try std.testing.expectEqual(@as(usize, 0), conn.sendStreams().len);

    _ = testStream(&conn, 100, 100, 100);
    try std.testing.expectEqual(@as(usize, 1), conn.sendStreams().len);

    conn.recordSentRange(1, 1000, testRange(4, 0, 100));
    conn.onAckFrame(testAck(1, 1), 1010);
    try std.testing.expectEqual(@as(usize, 0), conn.sendStreams().len);
}

test "zix http3 quic: Connection, a window of one grants the next stream once" {
    var conn = testConn();

    try std.testing.expectEqual(@as(u64, 2), conn.replenishBidiStreams(0, 1, 0).?);
    try std.testing.expect(conn.replenishBidiStreams(null, 1, 0) == null);
}

test "zix http3 quic: Connection, hasRangeRoom skips a slot still tracked" {
    var conn = testConn();
    conn.sent_ranges[0].in_flight = true;
    conn.sent_ranges[1].lost = true;

    try std.testing.expect(conn.hasRangeRoom());
    try std.testing.expectEqual(@as(usize, 2), conn.sent_ranges_cursor);
}

test "zix http3 quic: Connection, hasRangeRoom is false on a full ring" {
    var conn = testConn();
    for (&conn.sent_ranges) |*entry| entry.in_flight = true;

    try std.testing.expect(!conn.hasRangeRoom());
}

test "zix http3 quic: Connection, an acked packet gives its copy back" {
    var pool = try ReplyPool.init(std.testing.allocator, 2, 16);
    defer pool.deinit(std.testing.allocator);
    var conn = testConn();
    conn.replies = &pool;
    conn.recordReply(&conn.sent_ranges[0], 1, 1000, pool.hold("reply").?, 5);

    conn.onAckFrame(testAck(1, 1), 1010);

    try std.testing.expectEqual(@as(usize, 2), pool.free_count);
    try std.testing.expectEqual(@as(u64, 0), conn.bytes_in_flight);
    try std.testing.expect(!conn.sent_ranges[0].busy());
}

test "zix http3 quic: Connection, a lost packet keeps its copy" {
    var pool = try ReplyPool.init(std.testing.allocator, 2, 16);
    defer pool.deinit(std.testing.allocator);
    var conn = testConn();
    conn.replies = &pool;
    conn.recordReply(&conn.sent_ranges[0], 1, 1000, pool.hold("reply").?, 5);

    conn.onAckFrame(testAck(4, 4), 1010);

    try std.testing.expect(conn.sent_ranges[0].lost);
    try std.testing.expectEqual(@as(usize, 1), pool.free_count);
    try std.testing.expectEqual(@as(u64, 0), conn.bytes_in_flight);
}

test "zix http3 quic: Connection, a PTO marks an unanswered packet lost" {
    var pool = try ReplyPool.init(std.testing.allocator, 2, 16);
    defer pool.deinit(std.testing.allocator);
    var conn = testConn();
    conn.replies = &pool;
    conn.recordReply(&conn.sent_ranges[0], 1, 1000, pool.hold("reply").?, 5);

    const fired = conn.onMaintenance(1000 + 2_000_000, 30_000_000);

    try std.testing.expect(fired.resend);
    try std.testing.expect(conn.sent_ranges[0].lost);
}

test "zix http3 quic: Connection, releaseAllReplies empties the ring" {
    var pool = try ReplyPool.init(std.testing.allocator, 2, 16);
    defer pool.deinit(std.testing.allocator);
    var conn = testConn();
    conn.replies = &pool;
    conn.recordReply(&conn.sent_ranges[0], 1, 1000, pool.hold("a").?, 1);
    conn.recordReply(&conn.sent_ranges[1], 2, 1000, pool.hold("b").?, 1);

    conn.releaseAllReplies();

    try std.testing.expectEqual(@as(usize, 2), pool.free_count);
}

test "zix http3 quic: Connection, replenishMaxData keeps the grant ahead" {
    var conn = testConn();
    const window: u64 = 1024;

    try std.testing.expect(conn.replenishMaxData(100, window) == null);
    try std.testing.expectEqual(@as(u64, 1024), conn.data_granted);
    try std.testing.expectEqual(@as(u64, 1624), conn.replenishMaxData(500, window).?);
    try std.testing.expectEqual(@as(u64, 2624), conn.replenishMaxData(1000, window).?);
    try std.testing.expect(conn.replenishMaxData(1, window) == null);
    try std.testing.expectEqual(@as(u64, 2624), conn.data_granted);
}

test "zix http3 quic: Connection, onAckFrame samples RTT at the acked largest" {
    var conn = testConn();
    conn.recordSentRange(5, 1000, testRange(0, 0, 100));
    try std.testing.expect(!conn.rtt.has_sample);

    conn.onAckFrame(testAck(5, 5), 1500);

    try std.testing.expect(conn.rtt.has_sample);
    try std.testing.expectEqual(@as(u64, 500), conn.rtt.smoothed_rtt);
    try std.testing.expect(!conn.sent_ranges[0].in_flight);
}

test "zix http3 quic: Connection, onAckFrame rewinds a stream on loss" {
    var conn = testConn();
    const slot = testStream(&conn, 1000, 300, 0);
    conn.recordSentRange(1, 1000, testRange(4, 0, 100));
    conn.recordSentRange(2, 1000, testRange(4, 100, 100));
    conn.recordSentRange(3, 1000, testRange(4, 200, 100));

    conn.onAckFrame(testAck(4, 4), 1010);

    try std.testing.expectEqual(@as(usize, 0), slot.sent);
    try std.testing.expect(!conn.sent_ranges[0].in_flight);
    try std.testing.expect(conn.sent_ranges[1].in_flight);
}

test "zix http3 quic: Connection, an acked range does not rewind the stream" {
    var conn = testConn();
    const slot = testStream(&conn, 1000, 300, 0);
    conn.recordSentRange(1, 1000, testRange(4, 0, 100));

    conn.onAckFrame(testAck(1, 1), 1010);

    try std.testing.expectEqual(@as(usize, 300), slot.sent);
}

test "zix http3 quic: Connection, an ACK drains flight and grows the window" {
    var conn = testConn();
    const start_window = conn.cc.congestion_window;
    conn.recordSentRange(1, 1000, testRange(4, 0, 1200));
    conn.recordSentRange(2, 1000, testRange(4, 1200, 1200));
    try std.testing.expectEqual(@as(u64, 2400), conn.bytes_in_flight);

    conn.onAckFrame(testAck(2, 1), 1100);

    try std.testing.expectEqual(@as(u64, 0), conn.bytes_in_flight);
    try std.testing.expectEqual(start_window + 2400, conn.cc.congestion_window);
}

test "zix http3 quic: Connection, a loss is one congestion event" {
    var conn = testConn();
    const slot = testStream(&conn, 10_000, 400, 0);
    for (0..4) |index| {
        conn.recordSentRange(index + 1, 1000, testRange(4, index * 100, 100));
    }
    const before = conn.cc.congestion_window;

    conn.onAckFrame(testAck(4, 4), 1010);

    try std.testing.expectEqual(@as(usize, 0), slot.sent);
    try std.testing.expectEqual(@as(u64, 200), conn.bytes_in_flight);
    try std.testing.expect(conn.cc.congestion_window < before);
}

test "zix http3 quic: Connection, a ring overwrite reclaims in-flight bytes" {
    var conn = testConn();
    for (0..MAX_SENT_RANGES) |entry| {
        conn.recordSentRange(@intCast(entry), 1000, testRange(4, entry * 100, 100));
    }
    try std.testing.expectEqual(@as(u64, MAX_SENT_RANGES * 100), conn.bytes_in_flight);

    conn.recordSentRange(MAX_SENT_RANGES, 1000, testRange(4, MAX_SENT_RANGES * 100, 100));
    try std.testing.expectEqual(@as(u64, MAX_SENT_RANGES * 100), conn.bytes_in_flight);
}

test "zix http3 quic: Connection, a ring overwrite drains the stream's unacked" {
    var conn = testConn();
    const total = MAX_SENT_RANGES * 100;
    _ = testStream(&conn, total, total, total);
    for (0..MAX_SENT_RANGES) |entry| {
        conn.recordSentRange(@intCast(entry), 1000, testRange(4, entry * 100, 100));
    }

    conn.recordSentRange(MAX_SENT_RANGES, 1000, testRange(4, total, 100));

    try std.testing.expectEqual(@as(usize, total - 100), conn.send_streams[0].unacked);
    try std.testing.expectEqual(@as(u64, total), conn.bytes_in_flight);
}

test "zix http3 quic: Connection, a stream retires once sent and acked" {
    var conn = testConn();
    _ = testStream(&conn, 200, 200, 200);
    conn.recordSentRange(1, 1000, testRange(4, 0, 100));
    conn.recordSentRange(2, 1000, testRange(4, 100, 100));

    conn.onAckFrame(testAck(1, 1), 1010);
    try std.testing.expect(conn.send_streams[0].active);
    try std.testing.expectEqual(@as(usize, 100), conn.send_streams[0].unacked);

    conn.onAckFrame(testAck(2, 2), 1020);
    try std.testing.expect(!conn.send_streams[0].active);
}

test "zix http3 quic: Connection, a lost tail keeps the stream retransmittable" {
    var conn = testConn();
    _ = testStream(&conn, 300, 300, 300);
    for (0..3) |index| {
        conn.recordSentRange(index + 1, 1000, testRange(4, index * 100, 100));
    }

    conn.onAckFrame(testAck(4, 4), 1010);

    try std.testing.expect(conn.send_streams[0].active);
    try std.testing.expectEqual(@as(usize, 0), conn.send_streams[0].sent);
}

test "zix http3 quic: Connection, onAckFrame resets the PTO backoff" {
    var conn = testConn();
    conn.pto_backoff = 3;
    conn.recordSentRange(5, 1000, testRange(0, 0, 100));

    conn.onAckFrame(testAck(5, 5), 1500);

    try std.testing.expectEqual(@as(u6, 0), conn.pto_backoff);
}

test "zix http3 quic: Connection, a PTO recovers a lost tail without an ACK" {
    var conn = testConn();
    _ = testStream(&conn, 300, 300, 300);
    for (0..3) |index| {
        conn.recordSentRange(index + 1, 1000, testRange(4, index * 100, 100));
    }

    const early = conn.onMaintenance(1000 + 500_000, 30_000_000);
    try std.testing.expect(!early.resend);
    try std.testing.expect(!early.idle);

    const before_window = conn.cc.congestion_window;
    const fired = conn.onMaintenance(1000 + 2_000_000, 30_000_000);
    try std.testing.expect(fired.resend);
    try std.testing.expect(!fired.idle);
    try std.testing.expectEqual(@as(usize, 0), conn.send_streams[0].sent);
    try std.testing.expectEqual(@as(u64, 0), conn.bytes_in_flight);
    try std.testing.expectEqual(@as(u6, 1), conn.pto_backoff);
    try std.testing.expectEqual(before_window, conn.cc.congestion_window);
}

test "zix http3 quic: Connection, onMaintenance evicts a silent peer" {
    var conn = testConn();
    conn.last_activity_us = 1_000_000;

    try std.testing.expect(!conn.onMaintenance(1_000_000 + 5_000_000, 30_000_000).idle);
    try std.testing.expect(conn.onMaintenance(1_000_000 + 30_000_000, 30_000_000).idle);
}

test "zix http3 quic: Connection, loss never evicts a live peer" {
    var conn = testConn();
    _ = testStream(&conn, 300, 300, 100);
    conn.recordSentRange(1, 0, testRange(4, 0, 100));
    conn.last_activity_us = 99_000_000;
    conn.pto_backoff = MAX_PTO_BACKOFF;

    const result = conn.onMaintenance(100_000_000, 30_000_000);

    try std.testing.expect(result.resend);
    try std.testing.expect(!result.idle);
    try std.testing.expectEqual(MAX_PTO_BACKOFF, conn.pto_backoff);
}

test "zix http3 quic: Connection, an idle peer is evicted with bytes in flight" {
    var conn = testConn();
    _ = testStream(&conn, 300, 100, 100);
    conn.recordSentRange(1, 1_000_000, testRange(4, 0, 100));
    conn.last_activity_us = 1_000_000;

    try std.testing.expect(conn.onMaintenance(1_000_000 + 30_000_000, 30_000_000).idle);
}

test "zix http3 quic: Connection, a draining peer is evicted at once" {
    var conn = testConn();
    conn.last_activity_us = 100_000_000;
    conn.close_state = .draining;

    const outcome = conn.onMaintenance(100_000_000 + 100_000, 30_000_000);

    try std.testing.expect(outcome.idle);
    try std.testing.expect(!outcome.resend);
}

test "zix http3 quic: Connection, nothing in flight is a healthy rest" {
    var conn = testConn();
    conn.last_activity_us = 1_000;

    const outcome = conn.onMaintenance(2_000, 30_000_000);

    try std.testing.expect(!outcome.resend);
    try std.testing.expect(!outcome.idle);
}

test "zix http3 quic: Connection, releaseAllStaticPins clears every pin" {
    var conn = testConn();
    const slot = testStream(&conn, 100, 0, 0);
    slot.static_slot = 3;

    conn.releaseAllStaticPins();

    try std.testing.expect(slot.static_slot == null);
}

test "zix http3 quic: Connection, a Handshake ACK gives an RTT sample and the slot back" {
    var pool = try ReplyPool.init(std.testing.allocator, 4, 8);
    defer pool.deinit(std.testing.allocator);
    var conn = testConn();
    conn.replies = &pool;
    try std.testing.expect(conn.flight.push(pool.hold("flight").?, .handshake));
    conn.flight.packets[0].markSent(conn.flight.takePacketNumber(.handshake), 1_000);

    conn.onHandshakeAck(.handshake, testAck(0, 0), 21_000);

    try std.testing.expectEqual(@as(u64, 20_000), conn.rtt.smoothed_rtt);
    try std.testing.expectEqual(@as(usize, 4), pool.free_count);
}

test "zix http3 quic: Connection, flightDue waits for the Probe Timeout" {
    var pool = try ReplyPool.init(std.testing.allocator, 4, 8);
    defer pool.deinit(std.testing.allocator);
    var conn = testConn();
    conn.replies = &pool;
    try std.testing.expect(!conn.flightDue(std.math.maxInt(u64)));

    try std.testing.expect(conn.flight.push(pool.hold("flight").?, .initial));
    conn.flight.packets[0].markSent(conn.flight.takePacketNumber(.initial), 1_000);

    try std.testing.expect(!conn.flightDue(1_000_000));
    try std.testing.expect(conn.flightDue(1_100_000));

    conn.endFlight();
    try std.testing.expectEqual(@as(usize, 4), pool.free_count);
}

