//! ZIX Webrtc sctp association state
//!
//! ### file: src/zix/udp/webrtc/sctp/association/state.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Where the association is (RFC 9260 4).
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
const Association = @import("Association.zig");
const Identity = @import("Identity.zig");
const association = @import("../association.zig");
const chunk = @import("../chunk.zig");
const cookie = @import("../cookie.zig");
const error_cause = @import("../error_cause.zig");
const packet = @import("../packet.zig");

// --------------------------------------------------------- //
// Public:

/// Where the association is (RFC 9260 4).
pub const State = enum {
    CLOSED,
    /// An INIT went out and its answer has not come back.
    COOKIE_WAIT,
    /// A COOKIE ECHO went out and its answer has not come back.
    COOKIE_ECHOED,
    ESTABLISHED,
    /// A SHUTDOWN went out.
    SHUTDOWN_SENT,
    /// A SHUTDOWN arrived, and this endpoint is draining what it still has to send.
    SHUTDOWN_RECEIVED,
    /// A SHUTDOWN ACK went out.
    SHUTDOWN_ACK_SENT,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const responder_secret: [cookie.SECRET_LEN]u8 = @splat(0x11);
const client_identity: Identity = .{
    .tag = 0x11112222,
    .initial_tsn = 1000,
};
const server_identity: Identity = .{
    .tag = 0x33334444,
    .initial_tsn = 5000,
};

fn testPair(allocator: std.mem.Allocator) !struct { client: Association, server: Association } {
    return .{
        .client = try Association.init(allocator, .{}, responder_secret, client_identity),
        .server = try Association.init(allocator, .{}, responder_secret, server_identity),
    };
}

/// Run the four-way handshake between two associations and leave both established.
fn handshake(client: *Association, server: *Association, now_ms: u64) !void {
    var client_out: [association.MAX_REPLY_BYTES]u8 = undefined;
    var server_out: [association.MAX_REPLY_BYTES]u8 = undefined;

    const init_packet = try client.connect(&client_out);
    const init_ack = (try server.handle(init_packet, now_ms, &server_out)).reply.?;
    const cookie_echo = (try client.handle(init_ack, now_ms, &client_out)).reply.?;
    const cookie_ack = (try server.handle(cookie_echo, now_ms, &server_out)).reply.?;

    _ = try client.handle(cookie_ack, now_ms, &client_out);
}

test "zix webrtc sctp: association handshake, four packets bring both sides up" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try handshake(&pair.client, &pair.server, 1_000);

    try std.testing.expectEqual(State.ESTABLISHED, pair.client.state);
    try std.testing.expectEqual(State.ESTABLISHED, pair.server.state);
}

test "zix webrtc sctp: association handshake, the INIT packet carries a zero verification tag" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    var out: [association.MAX_REPLY_BYTES]u8 = undefined;
    const parsed = try packet.parse(try pair.client.connect(&out));

    try std.testing.expectEqual(@as(u32, 0), parsed.verification_tag);
    try std.testing.expectEqual(chunk.Type.INIT, parsed.firstChunkType());
    try std.testing.expectEqual(State.COOKIE_WAIT, pair.client.state);
}

test "zix webrtc sctp: association handshake, the responder is stateless before the cookie" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    var client_out: [association.MAX_REPLY_BYTES]u8 = undefined;
    var server_out: [association.MAX_REPLY_BYTES]u8 = undefined;

    const init_packet = try pair.client.connect(&client_out);
    _ = try pair.server.handle(init_packet, 1_000, &server_out);

    // A flood of INITs must cost the responder one signature each and nothing else.
    try std.testing.expectEqual(State.CLOSED, pair.server.state);
    try std.testing.expectEqual(@as(u32, 0), pair.server.peer_tag);
}

test "zix webrtc sctp: association handshake, a stale cookie is answered with an error" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    var client_out: [association.MAX_REPLY_BYTES]u8 = undefined;
    var server_out: [association.MAX_REPLY_BYTES]u8 = undefined;

    const init_packet = try pair.client.connect(&client_out);
    const init_ack = (try pair.server.handle(init_packet, 1_000, &server_out)).reply.?;
    const cookie_echo = (try pair.client.handle(init_ack, 1_000, &client_out)).reply.?;

    const late = 1_000 + cookie.DEFAULT_LIFETIME_MS + 1;
    const answer = try packet.parse(
        (try pair.server.handle(cookie_echo, late, &server_out)).reply.?,
    );

    try std.testing.expectEqual(chunk.Type.ERROR, answer.firstChunkType());
    try std.testing.expectEqual(State.CLOSED, pair.server.state);

    const cause = error_cause.find(answer.find(.ERROR).?.value, .STALE_COOKIE).?;
    try std.testing.expectEqual(@as(u32, 1_000), cause.staleness().?);
}

test "zix webrtc sctp: association handshake, a cookie signed by nobody is dropped in silence" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    var out: [association.MAX_REPLY_BYTES]u8 = undefined;
    var forged: [cookie.COOKIE_LEN]u8 = @splat(0);
    forged[0] = cookie.VERSION;

    var writer = try packet.Writer.init(&out, 5000, 5000, 0x33334444);
    try writer.addChunk(.COOKIE_ECHO, 0, &forged);
    const bytes = try writer.finish();

    var reply_buf: [association.MAX_REPLY_BYTES]u8 = undefined;
    const outcome = try pair.server.handle(bytes, 1_000, &reply_buf);

    try std.testing.expect(outcome.reply == null);
    try std.testing.expectEqual(State.CLOSED, pair.server.state);
}

test "zix webrtc sctp: association shutdown, the three-step close ends with both sides closed" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try handshake(&pair.client, &pair.server, 1_000);

    var client_out: [association.MAX_REPLY_BYTES]u8 = undefined;
    var server_out: [association.MAX_REPLY_BYTES]u8 = undefined;

    const shutdown_packet = try pair.client.shutdown(&client_out);
    try std.testing.expectEqual(State.SHUTDOWN_SENT, pair.client.state);

    const shutdown_ack = (try pair.server.handle(shutdown_packet, 2_000, &server_out)).reply.?;
    try std.testing.expectEqual(State.SHUTDOWN_ACK_SENT, pair.server.state);

    const complete_outcome = try pair.client.handle(shutdown_ack, 2_010, &client_out);
    try std.testing.expect(complete_outcome.closed);
    try std.testing.expectEqual(State.CLOSED, pair.client.state);

    const final_outcome = try pair.server.handle(complete_outcome.reply.?, 2_020, &server_out);
    try std.testing.expect(final_outcome.closed);
    try std.testing.expectEqual(State.CLOSED, pair.server.state);
}

test "zix webrtc sctp: association abort, the peer sees it and never answers it" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try handshake(&pair.client, &pair.server, 1_000);

    var client_out: [association.MAX_REPLY_BYTES]u8 = undefined;
    const abort_packet = try pair.client.abort(&client_out, "going away");

    var server_out: [association.MAX_REPLY_BYTES]u8 = undefined;
    const outcome = try pair.server.handle(abort_packet, 2_000, &server_out);

    try std.testing.expect(outcome.aborted);
    try std.testing.expectEqual(State.CLOSED, pair.server.state);

    // RFC 9260 3.3.7: an abort is never answered with an abort.
    try std.testing.expect(outcome.reply == null);
}

