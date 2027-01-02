//! ZIX Webrtc datachannel peer
//!
//! ### file: src/zix/udp/webrtc/datachannel/peer.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! WebRTC data channels over one SCTP association (RFC 8831, RFC 8832).
//!
//! ### note:
//!
//! - Which identifiers this endpoint may open on comes from the DTLS role, so the role has to be
//!   the one the handshake actually took. Guessing it opens every channel on identifiers the
//!   peer owns, and a correct peer refuses all of them (RFC 8832 6).
//! - A channel this endpoint opened is reported open when the peer's DATA_CHANNEL_ACK arrives.
//!   If the peer's first user message overtakes that acknowledgement, which an unordered channel
//!   allows, the message is delivered and the channel is open from then on, with the message
//!   itself as the notification.
//! - Closing a channel takes two stream resets, one each way (RFC 8831 6.7), so a close is not
//!   finished until the peer has reset its own outgoing stream too. The identifier is only free
//!   for reuse after that, which is why it is released when the close is reported and not when
//!   it is asked for.
//! - A close the peer refuses leaves the channel unusable and its identifier retired, because
//!   reusing an identifier whose sequence numbering was never reset attaches the next channel's
//!   messages to the old one. Asking again is the caller's call, and calling `closeChannel` a
//!   second time is what re-arms it.
//! - Anything malformed closes one channel, never the association. An unreadable
//!   DATA_CHANNEL_OPEN, a payload identifier this endpoint does not carry, and user data on a
//!   stream with no channel are all channel-level faults (RFC 8831 6.6, RFC 8832 6).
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

/// Largest DATA_CHANNEL_OPEN this endpoint builds, which caps the label and protocol it can
/// send.
pub const MAX_OPEN_BYTES: usize = 512;

/// Something the application has to know about.
pub const Event = union(enum) {
    /// A channel is usable, carrying its stream identifier.
    CHANNEL_OPEN: u16,
    /// A channel finished closing and its identifier is free again.
    CHANNEL_CLOSED: u16,
    MESSAGE: Incoming,
};

/// Setup for the channels on one association.
pub const Config = @import("peer/Config.zig");

/// What to open a channel with.
pub const OpenRequest = @import("peer/OpenRequest.zig");

/// One message that arrived on a channel.
pub const Incoming = @import("peer/Incoming.zig");

/// The data channels on one association.
pub const Peer = @import("peer/Peer.zig");

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const registry = @import("registry.zig");

test "zix webrtc datachannel: peer, MAX_OPEN_BYTES holds the longest label and protocol" {
    const dcep = @import("dcep.zig");
    const limits: registry.Limits = .{};

    try std.testing.expect(MAX_OPEN_BYTES >= dcep.OPEN_FIXED_LEN +
        limits.max_label_bytes + limits.max_protocol_bytes);
}

test "zix webrtc datachannel: peer, Event carries the stream identifier of an open channel" {
    const event: Event = .{ .CHANNEL_OPEN = 65534 };

    try std.testing.expectEqual(@as(u16, 65534), event.CHANNEL_OPEN);
}

