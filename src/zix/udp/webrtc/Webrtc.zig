//! ZIX Webrtc Webrtc
//!
//! ### file: src/zix/udp/webrtc/Webrtc.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The `zix.Webrtc` namespace: the data channel and media server, and the protocol parts under
//! it.
//!
//! ### note:
//!
//! - One UDP port carries ICE, DTLS, SCTP, and SRTP, told apart by the first byte of each
//!   datagram (RFC 7983 7).
//! - zix answers, it does not dial: the ICE agent is lite (RFC 8445 2.3) and the DTLS role is
//!   always server.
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
const connection = @import("connection.zig");
const tlz = @import("tlz");

// --------------------------------------------------------- //
// Public:

/// WebRTC server: Server.init(handler, config), then run().
pub const Server = @import("server.zig").Server;
/// Application handler type: fn (event, ctx) anyerror!void.
pub const HandlerFn = @import("handler.zig").HandlerFn;
/// What a handler is called for: a channel opened, a channel closed, or a message.
pub const Event = @import("event.zig").Event;
/// One message that arrived on a data channel.
pub const Message = @import("Message.zig");
/// Which of the two payload kinds a message travels as.
pub const Kind = @import("datachannel/payload.zig").Kind;
/// What a handler answers through.
pub const Context = @import("Context.zig");
/// What to open a channel with, when the server opens one.
pub const OpenRequest = @import("datachannel/peer/OpenRequest.zig");
/// Server config: address, ICE credentials, TLS, limits, deadlines, logger.
pub const ServerConfig = @import("ServerConfig.zig");
/// Dispatch model.
pub const DispatchModel = @import("../../shared/dispatch.zig").Model;

/// One answering peer's state machine, driven by datagrams and the caller's clock. A whole
/// session runs on it with no socket.
pub const Connection = connection.Connection;
/// What one connection is built with.
pub const ConnectionOptions = connection.Options;
/// The random values one connection starts with.
pub const Secrets = connection.Secrets;

/// First-byte demultiplexing (RFC 7983 7).
pub const demux = @import("demux.zig");
/// STUN message codec (RFC 8489).
pub const stun = @import("stun/message.zig");
/// STUN binding responder.
pub const stun_binding = @import("stun/binding.zig");
/// ICE lite responder (RFC 8445 2.5).
pub const ice_lite = @import("ice/lite.zig");
/// ICE connectivity check.
pub const ice_check = @import("ice/check.zig");
/// ICE ufrag and password rules.
pub const ice_credentials = @import("ice/credentials.zig");
/// ICE candidate priority and foundation.
pub const ice_candidate = @import("ice/candidate.zig");
/// SCTP association state machine (RFC 9260).
pub const sctp = @import("sctp/association.zig");
/// SCTP chunk framing.
pub const sctp_chunk = @import("sctp/chunk.zig");
/// SCTP packet framing.
pub const sctp_packet = @import("sctp/packet.zig");
/// Data channel establishment messages (RFC 8832).
pub const dcep = @import("datachannel/dcep.zig");
/// The channels of one association (RFC 8831).
pub const datachannel = @import("datachannel/peer.zig");
/// Payload protocol identifiers.
pub const payload = @import("datachannel/payload.zig");
/// SDP offer reader.
pub const sdp_offer = @import("sdp/offer.zig");
/// SDP answer writer.
pub const sdp_answer = @import("sdp/answer.zig");
/// The certificate hash an answer publishes (RFC 8122).
pub const sdp_fingerprint = @import("sdp/fingerprint.zig");
/// One offered media section.
pub const sdp_media_offer = @import("sdp/media_offer.zig");
/// One answered media section.
pub const sdp_media_answer = @import("sdp/media_answer.zig");
/// SRTP protection (RFC 3711).
pub const srtp = @import("media/srtp.zig");
/// RTP fixed header (RFC 3550 5.1).
pub const rtp = @import("media/rtp.zig");
/// RTCP compound framing (RFC 3550 6).
pub const rtcp = @import("media/rtcp.zig");
/// The DTLS 1.2 server steps.
pub const dtls = tlz.Dtls.Server;
/// The DTLS 1.2 client steps, for a caller that builds the other side.
pub const dtls_client = tlz.Dtls.Client;
/// DTLS record framing.
pub const dtls_record = tlz.Dtls.record;
/// DTLS handshake framing and reassembly.
pub const dtls_handshake = tlz.Dtls.handshake;
/// DTLS hello messages.
pub const dtls_hello = tlz.Dtls.hello;

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const Self = @This();

test "zix webrtc: Webrtc, every export resolves" {
    std.testing.refAllDecls(Self);
}

test "zix webrtc: Webrtc, Server binds a handler to a config" {
    const Handler = struct {
        fn onEvent(_: Event, _: *Context) anyerror!void {}
    };
    const server = Server.init(Handler.onEvent, .{
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        .ip = "127.0.0.1",
        .port = 9083,
        .dispatch_model = .ASYNC,
    });

    try std.testing.expectEqual(@as(u16, 9083), server.config.port);
}

test "zix webrtc: Webrtc, one connection runs without a server" {
    try std.testing.expect(@hasDecl(Connection, "handle"));
    try std.testing.expect(@hasDecl(Connection, "nextOutbound"));
    try std.testing.expect(@hasDecl(Connection, "tick"));
}

