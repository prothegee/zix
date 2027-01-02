//! ZIX example webrtc datachannel echo
//!
//! ### file: examples/webrtc/webrtc_datachannel_echo.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A WebRTC data channel echo server: every message goes back on the channel it
//! arrived on.
//!
//! ### note:
//!
//! One UDP port carries everything: the ICE checks, the DTLS handshake, the SCTP
//! association, and the channels over it (RFC 7983 7).
//!
//! zix answers, it never dials. There is no signalling in this example, so the ICE
//! credentials are fixed and the peer has to be told the same strings. A browser
//! learns them from an SDP answer instead, see webrtc_datachannel_chat.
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
const zix = @import("zix");

// --------------------------------------------------------- //

const IP: []const u8 = "127.0.0.1";
const PORT: u16 = 9083;
// .ASYNC is one worker. On Linux .EPOLL and .URING run one worker per CPU, and each
// worker holds its own peers.
const DISPATCH_MODEL: zix.Webrtc.DispatchModel = .ASYNC;

// The credentials both sides are told, in place of an SDP exchange.
const LOCAL_UFRAG: []const u8 = "zixanswer";
const LOCAL_PASSWORD: []const u8 = "zixanswerpasswordaaaaaa";
const PEER_UFRAG: []const u8 = "zixdialer";

// The DTLS suite is ECDHE-ECDSA, so the key has to be P-256.
const CERT: []const u8 = "examples/certs/ecdsa_p256_cert.pem";
const KEY: []const u8 = "examples/certs/ecdsa_p256_key.pem";

// --------------------------------------------------------- //

// The payload is borrowed for the length of this call, and send copies it.
fn onEvent(event: zix.Webrtc.Event, ctx: *zix.Webrtc.Context) !void {
    switch (event) {
        .CHANNEL_OPEN => |channel| std.log.info("channel {d} open", .{channel}),
        .CHANNEL_CLOSED => |channel| std.log.info("channel {d} closed", .{channel}),
        .MESSAGE => |message| {
            try ctx.send(message.channel, message.kind, message.payload);
        },
    }
}

// --------------------------------------------------------- //

// Usage (from the repository root):
// zig build zix-example-webrtc
// ./zig-out/bin/zix-example-webrtc_datachannel_echo-<triplet>-<mode>

pub fn main(init: std.process.Init) !void {
    const allocator = std.heap.smp_allocator;

    var tls = try zix.tlz.Context.init(allocator, init.io, .{
        .cert_path = CERT,
        .key_path = KEY,
    });
    defer tls.deinit();

    var server = zix.Webrtc.Server.init(onEvent, .{
        .io = init.io,
        .allocator = allocator,
        .ip = IP,
        .port = PORT,
        .dispatch_model = DISPATCH_MODEL,
        .ice_ufrag = LOCAL_UFRAG,
        .ice_password = LOCAL_PASSWORD,
        .peer_ice_ufrag = PEER_UFRAG,
        .tls = &tls,
    });
    defer server.deinit();

    std.log.info("webrtc echo on udp {s}:{d}", .{ IP, PORT });

    try server.run();
}

