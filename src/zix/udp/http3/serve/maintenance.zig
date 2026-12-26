//! ZIX Http3 serve maintenance
//!
//! ### file: src/zix/udp/http3/serve/maintenance.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Apply the client's ACK and credit frames to a connection, and run the timer
//! driven resend and idle sweep over the connection table.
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
const Connection = @import("../quic/Connection.zig");
const SendBatch = @import("../../datagram/SendBatch.zig");
const close = @import("../quic/close.zig");
const flow = @import("../quic/flow.zig");
const handshake = @import("handshake.zig");
const pump = @import("pump.zig");
const recovery = @import("../quic/recovery.zig");
const request = @import("../h3/request.zig");
const serve = @import("serve.zig");
const varint = @import("../quic/varint.zig");

// --------------------------------------------------------- //
// Private:

/// Send the lost coalesced packets of `conn` again, then pump every active send
/// stream after a PTO rewound it, with no ACK, MAX_STREAMS, or MAX_DATA to piggyback.
fn resumeStreams(
    conn: *Connection,
    tx: *SendBatch,
    fd: std.posix.socket_t,
    config: Config,
) void {
    pump.resendReplies(conn, tx, fd, conn.peer_addr);

    var ack_pending: ?u64 = null;
    var max_streams_pending: ?u64 = null;
    var max_data_pending: ?u64 = null;

    for (conn.sendStreams()) |*stream| {
        if (!stream.active) continue;

        _ = pump.pumpStream(
            conn,
            stream,
            tx,
            fd,
            conn.peer_addr,
            &ack_pending,
            &max_streams_pending,
            &max_data_pending,
            config,
        );
    }
}

/// Read one varint at `pos`, null when the payload ends inside it.
fn readVarint(payload: []const u8, pos: usize) ?varint.Varint {
    if (pos > payload.len) return null;

    return varint.read(payload[pos..]) catch |err| switch (err) {
        error.ZixHttp3_Varint_Truncated => null,
    };
}

// --------------------------------------------------------- //
// Public:

/// How often a worker runs sweepMaintenance, in microseconds. Short enough that a
/// PTO and an idle sweep fire close to their deadline.
pub const MAINTENANCE_INTERVAL_US: u64 = 5_000;

/// Walk a 1-RTT payload for ACK frames and apply each to the connection (RFC
/// 9000 19.3). A CONNECTION_CLOSE moves the connection to draining.
///
/// Note:
/// - A malformed frame stops the walk, the rest of the packet is ignored.
///
/// Param:
/// conn - *Connection (the connection)
/// payload - []const u8 (the decrypted 1-RTT payload)
///
/// Return:
/// - void
pub fn applyAcks(conn: *Connection, payload: []const u8) void {
    var pos: usize = 0;
    while (pos < payload.len) {
        const type_vi = readVarint(payload, pos) orelse break;
        const frame_type = type_vi.value;

        if (frame_type == 0x02 or frame_type == 0x03) {
            const parsed = flow.parseAck(payload[pos..], conn.ack_delay_exponent) catch |err|
                switch (err) {
                    // A malformed ACK ends the walk.
                    else => break,
                };
            conn.onAckFrame(parsed, recovery.nowUs());
            pos += parsed.consumed;
            continue;
        }

        if (request.isStreamFrameType(frame_type)) {
            const stream = request.parseStreamFrame(payload[pos..]) orelse break;
            pos += stream.consumed;
            continue;
        }

        if (frame_type == 0x1c or frame_type == 0x1d) {
            const next = close.closeTransition(conn.close_state, .recv_close);
            conn.close_state = next orelse conn.close_state;
            break;
        }

        const skipped = request.skipFrame(payload[pos..]) orelse break;
        pos += skipped;
    }
}

/// Walk a 1-RTT payload for MAX_DATA (0x10) and MAX_STREAM_DATA (0x11) and
/// raise the client's limits (RFC 9000 4.1). A smaller value never lowers one.
///
/// Param:
/// conn - *Connection (the connection)
/// payload - []const u8 (the decrypted 1-RTT payload)
///
/// Return:
/// - void
pub fn applyStreamCredit(conn: *Connection, payload: []const u8) void {
    var pos: usize = 0;
    while (pos < payload.len) {
        const type_vi = readVarint(payload, pos) orelse break;
        const frame_type = type_vi.value;

        if (frame_type == 0x02 or frame_type == 0x03) {
            const parsed = flow.parseAck(payload[pos..], conn.ack_delay_exponent) catch |err|
                switch (err) {
                    // A malformed ACK ends the walk.
                    else => break,
                };
            pos += parsed.consumed;
            continue;
        }

        if (request.isStreamFrameType(frame_type)) {
            const stream = request.parseStreamFrame(payload[pos..]) orelse break;
            pos += stream.consumed;
            continue;
        }

        if (frame_type == 0x10) {
            var cursor = pos + type_vi.len;
            const max = readVarint(payload, cursor) orelse break;
            cursor += max.len;
            if (max.value > conn.client_max_data) conn.client_max_data = max.value;
            pos = cursor;
            continue;
        }

        if (frame_type == 0x11) {
            var cursor = pos + type_vi.len;
            const sid = readVarint(payload, cursor) orelse break;
            cursor += sid.len;
            const max = readVarint(payload, cursor) orelse break;
            cursor += max.len;
            if (conn.findSendStream(sid.value)) |stream| {
                if (max.value > stream.stream_limit) stream.stream_limit = max.value;
            }
            pos = cursor;
            continue;
        }

        const skipped = request.skipFrame(payload[pos..]) orelse break;
        pos += skipped;
    }
}

/// Run the time-driven maintenance of every connection: resend after a PTO, also a
/// handshake packet, remove an idle or closed connection and hand back its static
/// pins and copies.
///
/// Param:
/// table - *serve.ConnTable (the worker's connections)
/// tx - *SendBatch (the worker's send batch)
/// fd - std.posix.socket_t (flushed on when the batch is full)
/// config - Config (idle limit, datagram size)
/// now_us - u64 (monotonic time)
///
/// Return:
/// - void
pub fn sweepMaintenance(
    table: *serve.ConnTable,
    tx: *SendBatch,
    fd: std.posix.socket_t,
    config: Config,
    now_us: u64,
) void {
    const max_idle_us: u64 = @as(u64, config.max_idle_ms) * std.time.us_per_ms;

    for (0..serve.ConnTable.SLOT_CAPACITY) |slot| {
        const conn = table.at(slot) orelse continue;

        const result = conn.onMaintenance(now_us, max_idle_us);
        if (result.resend) resumeStreams(conn, tx, fd, config);
        if (result.idle) {
            conn.releaseAllStaticPins();
            conn.releaseAllReplies();
            _ = table.remove(&conn.dcid);
            continue;
        }

        if (conn.flightDue(now_us)) handshake.sendWaiting(conn, tx, fd, conn.peer_addr);
    }
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const TEST_DCID = [_]u8{ 0x83, 0x94, 0xc8, 0xf0, 0x3e, 0x51, 0x57, 0x08 };

fn testConfig() Config {
    return .{
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        .ip = "127.0.0.1",
        .port = 0,
        .dispatch_model = .ASYNC,
    };
}

const TEST_FD: std.posix.socket_t = if (@import("builtin").target.os.tag == .windows)
    std.os.windows.INVALID_HANDLE_VALUE
else
    -1;

test "zix http3 serve: maintenance, applyStreamCredit raises both limits" {
    var conn = Connection.init(&TEST_DCID, 1200, 10);
    conn.reserveSendStream(0).?.* = .{
        .active = true,
        .stream_id = 0,
        .stream_limit = 1000,
    };
    const payload = [_]u8{ 0x10, 0x53, 0x88, 0x11, 0x00, 0x63, 0x28 };

    applyStreamCredit(&conn, &payload);

    try std.testing.expectEqual(@as(u64, 5000), conn.client_max_data);
    try std.testing.expectEqual(@as(u64, 9000), conn.send_streams[0].stream_limit);
}

test "zix http3 serve: maintenance, a smaller MAX_STREAM_DATA never lowers the limit" {
    var conn = Connection.init(&TEST_DCID, 1200, 10);
    conn.reserveSendStream(0).?.* = .{
        .active = true,
        .stream_id = 0,
        .stream_limit = 9000,
    };
    const lower = [_]u8{ 0x11, 0x00, 0x40, 0x64 };

    applyStreamCredit(&conn, &lower);

    try std.testing.expectEqual(@as(u64, 9000), conn.send_streams[0].stream_limit);
}

test "zix http3 serve: maintenance, a truncated MAX_DATA stops the walk" {
    var conn = Connection.init(&TEST_DCID, 1200, 10);
    const payload = [_]u8{ 0x10, 0x53 };

    applyStreamCredit(&conn, &payload);

    try std.testing.expectEqual(@as(u64, 0), conn.client_max_data);
}

test "zix http3 serve: maintenance, applyAcks feeds an ACK into onAckFrame" {
    var conn = Connection.init(&TEST_DCID, 1200, 10);
    conn.recordSentRange(10, recovery.nowUs(), .{
        .stream_id = 0,
        .offset = 0,
        .length = 100,
    });
    const payload = [_]u8{ 0x02, 0x0a, 0x00, 0x00, 0x03 };

    applyAcks(&conn, &payload);

    try std.testing.expect(conn.rtt.has_sample);
    try std.testing.expect(!conn.sent_ranges[0].in_flight);
}

test "zix http3 serve: maintenance, CONNECTION_CLOSE moves to draining" {
    var conn = Connection.init(&TEST_DCID, 1200, 10);
    const payload = [_]u8{ 0x1c, 0x00, 0x00, 0x00 };

    applyAcks(&conn, &payload);

    try std.testing.expect(conn.close_state == .draining);
}

test "zix http3 serve: maintenance, sweepMaintenance removes an idle connection" {
    const table = try std.testing.allocator.create(serve.ConnTable);
    defer std.testing.allocator.destroy(table);
    table.* = .{};

    const conn = Connection.init(&TEST_DCID, 1200, 10);
    _ = table.put(conn.dcid, conn) orelse return error.TestUnexpectedResult;
    var tx = try SendBatch.init(std.testing.allocator, 4, 4 * 1300);
    defer tx.deinit();

    sweepMaintenance(table, &tx, TEST_FD, testConfig(), 1_000);
    try std.testing.expectEqual(@as(usize, 1), table.count);

    sweepMaintenance(table, &tx, TEST_FD, testConfig(), 31_000_000);
    try std.testing.expectEqual(@as(usize, 0), table.count);
}

test "zix http3 serve: maintenance, sweepMaintenance sends a timed out ServerHello again" {
    const table = try std.testing.allocator.create(serve.ConnTable);
    defer std.testing.allocator.destroy(table);
    table.* = .{};
    var replies = try serve.openReplyPool(testConfig());
    defer replies.deinit(std.testing.allocator);
    var tx = try SendBatch.init(std.testing.allocator, 4, 4 * 1500);
    defer tx.deinit();
    const fresh = Connection.init(&TEST_DCID, 1200, 10);
    const conn = table.put(fresh.dcid, fresh) orelse return error.TestUnexpectedResult;
    conn.replies = &replies;
    conn.anti_amplification.onReceive(1200);
    try std.testing.expect(conn.flight.push(replies.hold("crypto").?, .initial));
    conn.flight.packets[0].markSent(conn.flight.takePacketNumber(.initial), 1_000);

    sweepMaintenance(table, &tx, TEST_FD, testConfig(), 500_000);
    try std.testing.expectEqual(@as(usize, 0), tx.count);

    sweepMaintenance(table, &tx, TEST_FD, testConfig(), 1_100_000);
    try std.testing.expectEqual(@as(usize, 1), tx.count);
}

