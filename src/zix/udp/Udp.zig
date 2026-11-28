//! ZIX Udp
//!
//! ### file: src/zix/udp/Udp.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Zix Udp namespace: the typed and raw UDP server surface.
//!
//! ### note:
//!
//! The UDP client is zix.Client.Udp, not part of this namespace.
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

// --------------------------------------------------------- //
// Public:

/// UDP server typed to a caller extern struct packet.
///
/// Usage:
/// ```zig
/// const MyServer = zix.Udp.Server(MyPacket);
///
/// var server = try MyServer.init(.{
///     .io = io,
///     .allocator = std.heap.smp_allocator,
///     .ip = "127.0.0.1",
///     .port = 9054,
///     .dispatch_model = .ASYNC,
///     .broadcast = true,
/// }, .{});
/// defer server.deinit();
///
/// try server.run();
/// ```
pub const Server = @import("server.zig").Server;

/// Raw datagram server bound to a HandlerFn, no fixed packet struct.
///
/// Usage:
/// ```zig
/// const EchoServer = zix.Udp.Raw(handler);
///
/// var server = try EchoServer.init(config, .{});
/// defer server.deinit();
///
/// try server.run();
/// ```
pub const Raw = @import("raw.zig").Raw;

/// Server config: address, dispatch model, batches, typed reply flags, logger.
pub const ServerConfig = @import("Config.zig");

/// Raw dispatch model.
pub const DispatchModel = @import("../shared/dispatch.zig").Model;

/// Wire byte order of a typed packet.
pub const Endianness = @import("endianness.zig").Endianness;

/// Feedback a typed client receives: ack, nack, or a packet.
pub const FeedbackResult = @import("feedback.zig").FeedbackResult;

/// Convert a packet to the wire byte order.
pub const toEndian = @import("packet.zig").toEndian;

/// Convert a packet from the wire byte order.
pub const fromEndian = @import("packet.zig").fromEndian;

/// Raw handler type: fn (datagram, peer, sink) void.
pub const HandlerFn = @import("handler.zig").HandlerFn;

/// Reply queue handed to a raw handler.
pub const Sink = @import("Sink.zig");

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const TestPacket = extern struct {
    id: [4]u8,
    value: u32,
};

fn testNoop(_: []const u8, _: *const std.Io.net.IpAddress, _: *@This().Sink) void {}

test "zix udp: Udp, Server builds a typed server" {
    const TypedServer = @This().Server(TestPacket);

    try std.testing.expect(@hasDecl(TypedServer, "init"));
    try std.testing.expect(@hasDecl(TypedServer, "deinit"));
    try std.testing.expect(@hasDecl(TypedServer, "run"));
}

test "zix udp: Udp, Raw builds a raw server" {
    const RawServer = @This().Raw(testNoop);

    try std.testing.expect(@hasDecl(RawServer, "init"));
    try std.testing.expect(@hasDecl(RawServer, "deinit"));
    try std.testing.expect(@hasDecl(RawServer, "run"));
}

test "zix udp: Udp, ServerConfig is the Config record" {
    try std.testing.expect(@This().ServerConfig == @import("Config.zig"));
}

test "zix udp: Udp, DispatchModel is the shared model" {
    try std.testing.expect(@This().DispatchModel == @import("../shared/dispatch.zig").Model);
}

test "zix udp: Udp, Endianness is the endianness enum" {
    try std.testing.expect(@This().Endianness == @import("endianness.zig").Endianness);
}

test "zix udp: Udp, FeedbackResult matches the feedback union" {
    const Feedback = @This().FeedbackResult(TestPacket);

    try std.testing.expect(Feedback == @import("feedback.zig").FeedbackResult(TestPacket));
}

test "zix udp: Udp, toEndian round-trips through fromEndian" {
    const pkt: TestPacket = .{
        .id = "abcd".*,
        .value = 0x01020304,
    };
    const back = @This().fromEndian(TestPacket, @This().toEndian(TestPacket, pkt, .BIG), .BIG);

    try std.testing.expectEqual(pkt.value, back.value);
}

test "zix udp: Udp, HandlerFn takes a datagram, peer, and sink" {
    const handler: @This().HandlerFn = testNoop;

    try std.testing.expect(handler == &testNoop);
}

test "zix udp: Udp, Sink is the reply queue" {
    try std.testing.expect(@This().Sink == @import("Sink.zig"));
    try std.testing.expect(@hasDecl(@This().Sink, "reply"));
    try std.testing.expect(@hasDecl(@This().Sink, "replyTo"));
}

test "zix udp: Udp, has no Client" {
    try std.testing.expect(!@hasDecl(@This(), "Client"));
    try std.testing.expect(!@hasDecl(@This(), "ClientConfig"));
}

test "zix udp: Udp, Server init rejects a zero port" {
    const result = @This().Server(TestPacket).init(.{
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        .ip = "127.0.0.1",
        .port = 0,
        .dispatch_model = .ASYNC,
    }, .{});

    try std.testing.expectError(error.ZixUdp_Server_PortNotConfigured, result);
}

