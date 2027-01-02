//! ZIX Webrtc dispatch test_support
//!
//! ### file: src/zix/udp/webrtc/dispatch/test_support.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What the dispatch tests share: a TLS context with no certificate file, a server config, and
//! an echo handler.
//!
//! ### note:
//!
//! Only test blocks import this file. Nothing in the engine reaches for it.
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
const Context = @import("../Context.zig");
const Event = @import("../event.zig").Event;
const ServerConfig = @import("../ServerConfig.zig");

const EcdsaP256 = std.crypto.sign.ecdsa.EcdsaP256Sha256;

// --------------------------------------------------------- //
// Private:

/// Mutable because tlz.Context owns its certificate bytes, so the field is not const.
var certificate_der = [_]u8{ 0x30, 0x03, 0x01, 0x02, 0x03 };

// --------------------------------------------------------- //
// Public:

pub const SERVER_UFRAG: []const u8 = "zixL";
pub const SERVER_PASSWORD: []const u8 = "zixlocalpasswordaaaaaa";
pub const PEER_UFRAG: []const u8 = "zixD";

/// Echo every message on the channel it came from.
pub fn echoHandler(event: Event, ctx: *Context) anyerror!void {
    switch (event) {
        .MESSAGE => |message| try ctx.send(message.channel, message.kind, message.payload),
        else => {},
    }
}

/// Take every message to the rest of the room.
pub fn broadcastHandler(event: Event, ctx: *Context) anyerror!void {
    switch (event) {
        .MESSAGE => |message| _ = ctx.broadcast(message.kind, message.payload),
        else => {},
    }
}

/// Ignore every event.
pub fn noopHandler(_: Event, _: *Context) anyerror!void {}

/// A TLS context with only the two fields this engine reads. Never deinit it.
pub fn tlsContext() !tlz.Context {
    var secret: [32]u8 = undefined;
    _ = try std.fmt.hexToBytes(
        &secret,
        "0b76f7f1c7bf6e20029ddb566795e58da5ba63ffbdb914bf699bfbed3147d32c",
    );
    const secret_key = try EcdsaP256.SecretKey.fromBytes(secret);

    return .{
        .allocator = std.testing.allocator,
        .cert_der = &certificate_der,
        .signing_key = .{ .ecdsa_p256 = try EcdsaP256.KeyPair.fromSecretKey(secret_key) },
        .alpn = &.{},
        .curves = &.{},
        .ciphers = &.{},
        .min_version = .TLS_1_3,
        .max_version = .TLS_1_3,
        .prefer_server_ciphers = false,
        .hsts_max_age_s = 0,
    };
}

/// A server config on the port the calling test owns.
pub fn serverConfig(tls: *tlz.Context, port: u16) ServerConfig {
    return .{
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        .ip = "127.0.0.1",
        .port = port,
        .dispatch_model = .ASYNC,
        .ice_ufrag = SERVER_UFRAG,
        .ice_password = SERVER_PASSWORD,
        .peer_ice_ufrag = PEER_UFRAG,
        .tls = tls,
        .max_peers = 4,
        // Short, so a pass with nothing to read comes back quickly.
        .tick_interval_ms = 20,
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc dispatch: test support, the config passes the ice length rules" {
    const credentials = @import("../ice/credentials.zig");
    var tls = try tlsContext();
    const config = serverConfig(&tls, 9083);
    const local: credentials.Credentials = .{
        .ufrag = config.ice_ufrag,
        .password = config.ice_password,
    };

    try local.validate();
}

test "zix webrtc dispatch: test support, the tls key is ecdsa p-256" {
    const tls = try tlsContext();

    try std.testing.expect(tls.signing_key == .ecdsa_p256);
}

