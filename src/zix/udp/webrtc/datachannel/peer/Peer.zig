//! ZIX Webrtc datachannel peer Peer
//!
//! ### file: src/zix/udp/webrtc/datachannel/peer/Peer.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The data channels on one association.
//!
//! ### note:
//!
//! Usage:
//! ```zig
//! var peer = Peer.init(allocator, &sctp_association, .{ .role = .DTLS_SERVER });
//! defer peer.deinit();
//!
//! var out: [1200]u8 = undefined;
//! _ = try peer.handle(datagram, now_ms, &out);
//!
//! while (try peer.nextEvent(now_ms)) |event| switch (event) {
//!     .MESSAGE => |message| handle(message),
//!     else => {},
//! };
//!
//! while (try peer.nextOutbound(now_ms, &out)) |packet| try dtls.write(packet);
//! ```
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
const Config = @import("Config.zig");
const Incoming = @import("Incoming.zig");
const OpenRequest = @import("OpenRequest.zig");
const association_mod = @import("../../sctp/association.zig");
const channel = @import("../channel.zig");
const cookie = @import("../../sctp/cookie.zig");
const dcep = @import("../dcep.zig");
const payload = @import("../payload.zig");
const peer_mod = @import("../peer.zig");
const reassembly = @import("../../sctp/reassembly.zig");
const reconfig = @import("../../sctp/reconfig.zig");
const registry = @import("../registry.zig");
const reset = @import("../reset.zig");

// --------------------------------------------------------- //
// Fields:

/// Borrowed, and must outlive this peer.
association: *association_mod.Association,
channels: registry.Registry,
resets: reset.Driver,
/// Whether the reset driver has been given the numbers only the handshake knows.
started: bool,

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// Map a channel error onto the same condition of this module.
fn channelError(err: channel.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_DatachannelChannelType_ConflictingReliability => {
            return Error.ZixWebrtc_DatachannelPeer_ConflictingReliability;
        },
        error.ZixWebrtc_DatachannelChannelType_UnknownChannelType => {
            return Error.ZixWebrtc_DatachannelPeer_UnknownChannelType;
        },
    };
}

/// Map a dcep error onto the same condition of this module.
fn dcepError(err: dcep.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_DatachannelDcep_BadLength => Error.ZixWebrtc_DatachannelPeer_BadLength,
        error.ZixWebrtc_DatachannelDcep_NoSpace => Error.ZixWebrtc_DatachannelPeer_NoSpace,
        error.ZixWebrtc_DatachannelDcep_Truncated => Error.ZixWebrtc_DatachannelPeer_Truncated,
        error.ZixWebrtc_DatachannelDcep_UnknownChannelType => {
            return Error.ZixWebrtc_DatachannelPeer_UnknownChannelType;
        },
        error.ZixWebrtc_DatachannelDcep_UnknownMessageType => {
            return Error.ZixWebrtc_DatachannelPeer_UnknownMessageType;
        },
    };
}

/// Map a Registry error onto the same condition of this module.
fn registryError(err: registry.Registry.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_DatachannelRegistry_BadStreamIdentifier => {
            return Error.ZixWebrtc_DatachannelPeer_BadStreamIdentifier;
        },
        error.ZixWebrtc_DatachannelRegistry_FieldTooLong => {
            return Error.ZixWebrtc_DatachannelPeer_FieldTooLong;
        },
        error.ZixWebrtc_DatachannelRegistry_OutOfMemory => {
            return Error.ZixWebrtc_DatachannelPeer_OutOfMemory;
        },
        error.ZixWebrtc_DatachannelRegistry_StreamInUse => {
            return Error.ZixWebrtc_DatachannelPeer_StreamInUse;
        },
        error.ZixWebrtc_DatachannelRegistry_TooManyChannels => {
            return Error.ZixWebrtc_DatachannelPeer_TooManyChannels;
        },
    };
}

/// Map a Driver error onto the same condition of this module.
fn driverError(err: reset.Driver.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_DatachannelReset_BadLength => Error.ZixWebrtc_DatachannelPeer_BadLength,
        error.ZixWebrtc_DatachannelReset_NoSpace => Error.ZixWebrtc_DatachannelPeer_NoSpace,
        error.ZixWebrtc_DatachannelReset_Truncated => Error.ZixWebrtc_DatachannelPeer_Truncated,
    };
}

/// Map a Association error onto the same condition of this module.
fn associationError(err: association_mod.Association.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_SctpAssociation_MessageTooLarge => {
            return Error.ZixWebrtc_DatachannelPeer_MessageTooLarge;
        },
        error.ZixWebrtc_SctpAssociation_NoSpace => Error.ZixWebrtc_DatachannelPeer_NoSpace,
        error.ZixWebrtc_SctpAssociation_NoUserData => Error.ZixWebrtc_DatachannelPeer_NoUserData,
        error.ZixWebrtc_SctpAssociation_NotEstablished => {
            return Error.ZixWebrtc_DatachannelPeer_NotEstablished;
        },
        error.ZixWebrtc_SctpAssociation_OutOfMemory => {
            return Error.ZixWebrtc_DatachannelPeer_OutOfMemory;
        },
        error.ZixWebrtc_SctpAssociation_ProtocolViolation => {
            return Error.ZixWebrtc_DatachannelPeer_ProtocolViolation;
        },
    };
}

/// Give the reset driver the numbers only a finished handshake knows.
fn ensureStarted(self: *Self) void {
    if (self.started) return;
    if (self.association.state != .ESTABLISHED) return;

    self.resets = reset.Driver.init(
        self.association.local.initial_tsn,
        self.association.peerInitialTsn(),
    );
    self.started = true;
}

/// Streams a channel can sit on, which needs both directions to exist.
fn negotiatedStreams(self: Self) u16 {
    return @min(self.association.outbound_streams, self.association.inbound_streams);
}

/// One message the association finished reassembling.
fn onMessage(
    self: *Self,
    message: reassembly.Message,
    now_ms: u64,
) Error!?peer_mod.Event {
    if (payload.isControl(message.payload_protocol)) return try self.onControl(message, now_ms);

    const found = self.channels.find(message.stream_identifier) orelse {
        // User data on a stream with no channel behind it (RFC 8832 6). Nothing here can be
        // delivered, and the stream is reset so the identifier can be used again.
        try self.refuseStream(message.stream_identifier);

        return null;
    };

    const incoming = payload.read(
        message.payload_protocol,
        message.payload,
    ) catch |err| switch (err) {
        else => {
            found.requestClose();

            return null;
        },
    };

    found.noteHeardFromPeer();

    return .{ .MESSAGE = .{
        .stream_identifier = message.stream_identifier,
        .kind = incoming.kind,
        .payload = incoming.payload,
    } };
}

/// One DCEP message.
fn onControl(
    self: *Self,
    message: reassembly.Message,
    now_ms: u64,
) Error!?peer_mod.Event {
    const kind = dcep.messageType(message.payload) catch |err| switch (err) {
        else => return null,
    };

    return switch (kind) {
        .OPEN => try self.onOpen(message, now_ms),
        .ACK => self.onAck(message.stream_identifier),
        // A DCEP message type this endpoint does not know cannot be answered sensibly, and
        // the channel it names is the only thing at stake.
        else => null,
    };
}

/// A DATA_CHANNEL_OPEN, which is the peer offering a channel.
fn onOpen(self: *Self, message: reassembly.Message, now_ms: u64) Error!?peer_mod.Event {
    const request = dcep.readOpen(message.payload) catch |err| switch (err) {
        else => {
            try self.refuseStream(message.stream_identifier);

            return null;
        },
    };

    const options = channel.optionsFor(
        request.channel_type,
        request.reliability_parameter,
    ) catch |err| switch (err) {
        else => {
            try self.refuseStream(message.stream_identifier);

            return null;
        },
    };

    _ = self.channels.add(.{
        .stream_identifier = message.stream_identifier,
        .options = options,
        .priority = request.priority,
        .label = request.label,
        .protocol = request.protocol,
        .opener = false,
    }, self.negotiatedStreams()) catch |err| switch (err) {
        error.ZixWebrtc_DatachannelRegistry_OutOfMemory => {
            return Error.ZixWebrtc_DatachannelPeer_OutOfMemory;
        },
        // Everything else is the peer offering something this endpoint will not take: an
        // identifier it does not own, one already in use, a label past the ceiling, or one
        // channel too many. All of them close the channel and send no acknowledgement
        // (RFC 8832 6).
        else => {
            try self.refuseStream(message.stream_identifier);

            return null;
        },
    };

    var body: [dcep.ACK_LEN]u8 = undefined;
    const ack = dcep.writeAck(&body) catch |err| return dcepError(err);

    self.sendControl(message.stream_identifier, ack, now_ms) catch |err| {
        _ = self.channels.remove(message.stream_identifier);

        return err;
    };

    return .{ .CHANNEL_OPEN = message.stream_identifier };
}

/// A DATA_CHANNEL_ACK, which is the peer taking a channel this endpoint offered.
fn onAck(self: *Self, stream_identifier: u16) ?peer_mod.Event {
    const found = self.channels.find(stream_identifier) orelse return null;

    // An acknowledgement for a channel already up says nothing new, and reporting it twice
    // would have the application open the same channel twice.
    if (found.state != .CONNECTING) return null;

    found.noteHeardFromPeer();

    return .{ .CHANNEL_OPEN = stream_identifier };
}

/// A RE-CONFIG chunk arrived.
fn onReconfig(self: *Self, value: []const u8) void {
    // A malformed chunk is dropped rather than answered. There is no sequence number to be
    // sure of in it, so any answer would be a guess at what it asked for.
    const handled = self.resets.handleValue(
        value,
        self.association.cumulativeTsn(),
    ) catch |err| switch (err) {
        else => return,
    };

    if (handled.peer_reset) |request| self.applyPeerReset(request);
    if (handled.completed) |done| self.applyCompletedReset(done);
}

/// The peer reset its outgoing streams, so the channels on them are half closed.
fn applyPeerReset(self: *Self, request: reconfig.OutgoingReset) void {
    var index: usize = 0;
    while (self.channels.at(index)) |item| : (index += 1) {
        if (!request.covers(item.stream_identifier)) continue;

        item.noteIncomingReset();
    }
}

/// The peer answered a reset this endpoint asked for.
fn applyCompletedReset(self: *Self, done: reset.Completed) void {
    const found = self.channels.find(done.stream_identifier) orelse return;

    if (!done.isSuccess()) return;

    self.association.resetOutboundStream(done.stream_identifier);
    found.noteOutgoingReset();
}

/// A held reset may now be performable.
fn releaseHeldReset(self: *Self) Error!void {
    const release = (self.resets.releaseDeferred(
        self.association.cumulativeTsn(),
    ) catch |err| return driverError(err)) orelse return;

    if (release.all) {
        var index: usize = 0;
        while (self.channels.at(index)) |item| : (index += 1) item.noteIncomingReset();

        return;
    }

    for (0..release.count) |index| {
        const found = self.channels.find(release.streams[index]) orelse continue;

        found.noteIncomingReset();
    }
}

/// Ask for the reset that closes the next channel waiting on one.
fn armPendingResets(self: *Self) Error!void {
    if (!self.association.supportsReconfig()) return;
    if (self.resets.isBusy()) return;

    var index: usize = 0;
    while (self.channels.at(index)) |item| : (index += 1) {
        if (item.state != .CLOSING) continue;
        if (item.reset_requested) continue;
        if (item.outgoing_reset_done) continue;

        // One request at a time (RFC 6525 5.1.1), so the rest wait for a later turn.
        if (self.resets.requestReset(
            item.stream_identifier,
            self.association.lastAssignedTsn(),
        ) catch |err| return driverError(err)) {
            item.reset_requested = true;
        }

        return;
    }
}

/// Close a stream this endpoint will not take what arrived on.
fn refuseStream(self: *Self, stream_identifier: u16) Error!void {
    // An offer landing on a stream that already has a channel closes that channel, which is
    // what RFC 8832 6 asks for and what stops the peer's next message being taken as part
    // of it.
    if (self.channels.find(stream_identifier)) |found| {
        found.requestClose();

        return;
    }

    if (!self.association.supportsReconfig()) return;

    // Only if nothing else is outstanding. A refusal that has to wait is dropped rather than
    // queued, and the peer asking again is what brings it back.
    _ = self.resets.requestReset(
        stream_identifier,
        self.association.lastAssignedTsn(),
    ) catch |err| return driverError(err);
}

/// Send a DCEP message, which is always ordered and fully reliable (RFC 8832 6).
fn sendControl(
    self: *Self,
    stream_identifier: u16,
    message: []const u8,
    now_ms: u64,
) Error!void {
    self.association.sendMessage(stream_identifier, message, .{
        .payload_protocol = @backingInt(payload.Identifier.DCEP),
        .unordered = false,
    }, now_ms) catch |err| return associationError(err);
}

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// A parameter length below the parameter header size.
    ZixWebrtc_DatachannelPeer_BadLength,
    /// The identifier belongs to the other side, or is outside what the association negotiated.
    ZixWebrtc_DatachannelPeer_BadStreamIdentifier,
    /// The channel is closing or already closed.
    ZixWebrtc_DatachannelPeer_ChannelClosed,
    /// A retransmission limit and a lifetime were both asked for.
    ZixWebrtc_DatachannelPeer_ConflictingReliability,
    /// A label or protocol longer than this endpoint accepts.
    ZixWebrtc_DatachannelPeer_FieldTooLong,
    /// A message grew past the reassembly limit.
    ZixWebrtc_DatachannelPeer_MessageTooLarge,
    /// A buffer handed in, or one in here, is too small for what had to go in it.
    ZixWebrtc_DatachannelPeer_NoSpace,
    /// Every identifier this endpoint owns is taken.
    ZixWebrtc_DatachannelPeer_NoStreamAvailable,
    /// No channel on that stream identifier.
    ZixWebrtc_DatachannelPeer_NoSuchChannel,
    /// SCTP cannot carry a chunk with no payload.
    ZixWebrtc_DatachannelPeer_NoUserData,
    /// The association is not up.
    ZixWebrtc_DatachannelPeer_NotEstablished,
    /// The allocator has no memory left.
    ZixWebrtc_DatachannelPeer_OutOfMemory,
    /// The peer did something the protocol does not allow.
    ZixWebrtc_DatachannelPeer_ProtocolViolation,
    /// A channel already sits on that identifier.
    ZixWebrtc_DatachannelPeer_StreamInUse,
    /// The channel table is at its ceiling.
    ZixWebrtc_DatachannelPeer_TooManyChannels,
    /// A parameter region that ends mid-parameter.
    ZixWebrtc_DatachannelPeer_Truncated,
    /// A channel type outside the six RFC 8832 5.1 defines.
    ZixWebrtc_DatachannelPeer_UnknownChannelType,
    /// A DCEP message type this endpoint does not implement.
    ZixWebrtc_DatachannelPeer_UnknownMessageType,
};

/// Build the channel layer over an association.
///
/// Note:
/// - The association does not have to be up yet. The numbers a stream reset needs are picked
///   up on the first call after the handshake finishes.
///
/// Param:
/// allocator - std.mem.Allocator (must reclaim, channels free their label as they close)
/// sctp - *association.Association (borrowed, must outlive this peer)
/// config - Config
///
/// Return:
/// - Peer
pub fn init(
    allocator: std.mem.Allocator,
    sctp: *association_mod.Association,
    config: Config,
) Self {
    return .{
        .association = sctp,
        .channels = registry.Registry.init(allocator, config.role, config.limits),
        .resets = reset.Driver.init(0, 0),
        .started = false,
    };
}

/// Free every channel still held.
///
/// Return:
/// - void
pub fn deinit(self: *Self) void {
    self.channels.deinit();
}

/// How many channels exist, in any state.
///
/// Return:
/// - usize
pub fn count(self: Self) usize {
    return self.channels.count();
}

/// The channel on a stream identifier.
///
/// Note:
/// - The pointer is valid until the next call that opens or closes a channel.
///
/// Param:
/// stream_identifier - u16
///
/// Return:
/// - ?*channel.Channel
pub fn find(self: *Self, stream_identifier: u16) ?*channel.Channel {
    return self.channels.find(stream_identifier);
}

/// The channel at a position, for walking every channel this peer has.
///
/// Note:
/// - Positions shift as channels open and close, so this is for one walk and not for holding
///   on to. `count()` bounds it, and the pointer lasts until the next open or close.
///
/// Param:
/// index - usize
///
/// Return:
/// - ?*channel.Channel, null past the last one
pub fn at(self: *Self, index: usize) ?*channel.Channel {
    return self.channels.at(index);
}

/// Open a channel and send the DATA_CHANNEL_OPEN that announces it.
///
/// Note:
/// - Messages may be sent on the channel at once, without waiting for the acknowledgement
///   (RFC 8832 6). They go out ordered until the peer is heard from.
///
/// Param:
/// request - OpenRequest
/// now_ms - u64 (monotonic milliseconds)
///
/// Return:
/// - u16, the stream identifier the channel took
/// - Error.ZixWebrtc_DatachannelPeer_NotEstablished if the association is not up
/// - Error.ZixWebrtc_DatachannelPeer_NoStreamAvailable,
///   Error.ZixWebrtc_DatachannelPeer_TooManyChannels,
///   Error.ZixWebrtc_DatachannelPeer_FieldTooLong
/// - Error.ZixWebrtc_DatachannelPeer_ConflictingReliability if a retransmission limit and a
///   lifetime were both asked for
/// - Error.ZixWebrtc_DatachannelPeer_NoSpace if the label and protocol do not fit MAX_OPEN_BYTES
/// - Error.ZixWebrtc_DatachannelPeer_OutOfMemory
pub fn openChannel(self: *Self, request: OpenRequest, now_ms: u64) Error!u16 {
    if (self.association.state != .ESTABLISHED) {
        return Error.ZixWebrtc_DatachannelPeer_NotEstablished;
    }

    self.ensureStarted();

    const streams = self.negotiatedStreams();
    const identifier = self.channels.availableIdentifier(
        streams,
    ) orelse return Error.ZixWebrtc_DatachannelPeer_NoStreamAvailable;

    const open: dcep.Open = .{
        .channel_type = channel.channelTypeFor(
            request.options,
        ) catch |err| return channelError(err),
        .priority = request.priority,
        .reliability_parameter = channel.reliabilityParameterFor(request.options),
        .label = request.label,
        .protocol = request.protocol,
    };

    var body: [peer_mod.MAX_OPEN_BYTES]u8 = undefined;
    const message = dcep.writeOpen(&body, open) catch |err| return dcepError(err);

    _ = self.channels.add(.{
        .stream_identifier = identifier,
        .options = request.options,
        .priority = request.priority,
        .label = request.label,
        .protocol = request.protocol,
        .opener = true,
    }, streams) catch |err| return registryError(err);
    errdefer _ = self.channels.remove(identifier);

    try self.sendControl(identifier, message, now_ms);

    return identifier;
}

/// Hand a message to a channel.
///
/// Note:
/// - An empty message is legal and goes out as the one zero byte RFC 8831 6.6 defines, so a
///   caller never has to pad it.
///
/// Param:
/// stream_identifier - u16
/// kind - payload.Kind (which of the two empty identifiers an empty message takes)
/// bytes - []const u8 (copied, so the caller's buffer may be reused)
/// now_ms - u64 (monotonic milliseconds)
///
/// Return:
/// - void
/// - Error.ZixWebrtc_DatachannelPeer_NoSuchChannel,
///   Error.ZixWebrtc_DatachannelPeer_ChannelClosed
/// - Error.ZixWebrtc_DatachannelPeer_NotEstablished, Error.ZixWebrtc_DatachannelPeer_NoSpace,
///   Error.ZixWebrtc_DatachannelPeer_OutOfMemory
pub fn sendMessage(
    self: *Self,
    stream_identifier: u16,
    kind: payload.Kind,
    bytes: []const u8,
    now_ms: u64,
) Error!void {
    const found = self.channels.find(
        stream_identifier,
    ) orelse return Error.ZixWebrtc_DatachannelPeer_NoSuchChannel;

    if (!found.isSendable()) return Error.ZixWebrtc_DatachannelPeer_ChannelClosed;

    const identifier = payload.identifierFor(kind, bytes.len);

    self.association.sendMessage(stream_identifier, payload.payloadFor(bytes), .{
        .payload_protocol = @backingInt(identifier),
        .unordered = !found.sendOrdered(),
        .reliability = found.reliability(now_ms),
    }, now_ms) catch |err| return associationError(err);
}

/// Start closing a channel.
///
/// Note:
/// - The reset that carries it goes out on a later `nextOutbound`, and the close is only
///   finished once the peer has reset its own stream too. Calling this again on a channel
///   whose reset was refused asks for it once more.
///
/// Param:
/// stream_identifier - u16
///
/// Return:
/// - void
/// - Error.ZixWebrtc_DatachannelPeer_NoSuchChannel
pub fn closeChannel(self: *Self, stream_identifier: u16) Error!void {
    const found = self.channels.find(
        stream_identifier,
    ) orelse return Error.ZixWebrtc_DatachannelPeer_NoSuchChannel;

    found.requestClose();
}

/// Handle one SCTP packet.
///
/// Note:
/// - Every packet has to come through here rather than through the association directly, or
///   a stream reset arrives with nothing to act on it.
///
/// Param:
/// datagram - []const u8 (payload of one DTLS record)
/// now_ms - u64 (monotonic milliseconds)
/// out - []u8 (at least association.MAX_REPLY_BYTES)
///
/// Return:
/// - association.Outcome, whose reply borrows `out`
/// - Error.ZixWebrtc_DatachannelPeer_ProtocolViolation,
///   Error.ZixWebrtc_DatachannelPeer_MessageTooLarge, Error.ZixWebrtc_DatachannelPeer_NoSpace,
///   Error.ZixWebrtc_DatachannelPeer_OutOfMemory
pub fn handle(
    self: *Self,
    datagram: []const u8,
    now_ms: u64,
    out: []u8,
) Error!association_mod.Outcome {
    const outcome = self.association.handle(
        datagram,
        now_ms,
        out,
    ) catch |err| return associationError(err);

    self.ensureStarted();

    if (outcome.reconfig) |value| self.onReconfig(value);

    try self.releaseHeldReset();

    return outcome;
}

/// The next thing the application has to know about.
///
/// Note:
/// - Call in a loop until it returns null. A message payload is valid until the next call,
///   so anything worth keeping is copied before asking for the next event.
/// - Acknowledgements for channels the peer opened are queued from here, so a caller that
///   never drains events never completes a handshake it was offered.
///
/// Param:
/// now_ms - u64 (monotonic milliseconds)
///
/// Return:
/// - ?Event
/// - Error.ZixWebrtc_DatachannelPeer_ProtocolViolation,
///   Error.ZixWebrtc_DatachannelPeer_MessageTooLarge, Error.ZixWebrtc_DatachannelPeer_NoSpace,
///   Error.ZixWebrtc_DatachannelPeer_OutOfMemory
pub fn nextEvent(self: *Self, now_ms: u64) Error!?peer_mod.Event {
    // Messages first. A stream reset waits for everything sent before it (RFC 6525 5.2.2),
    // so reporting the close ahead of them would lose the last message on the channel.
    while (self.association.nextMessage() catch |err| return associationError(err)) |message| {
        if (try self.onMessage(message, now_ms)) |event| return event;
    }

    if (self.channels.takeClosed()) |identifier| return .{ .CHANNEL_CLOSED = identifier };

    return null;
}

/// The next packet to send.
///
/// Note:
/// - Stream resets go before data, because a peer waiting on an answer to a reset is a peer
///   that cannot start another one.
///
/// Param:
/// now_ms - u64 (monotonic milliseconds)
/// out - []u8 (the path maximum)
///
/// Return:
/// - ?[]const u8, a packet to send, borrowing `out`
/// - Error.ZixWebrtc_DatachannelPeer_NoSpace
pub fn nextOutbound(self: *Self, now_ms: u64, out: []u8) Error!?[]const u8 {
    self.ensureStarted();

    try self.armPendingResets();

    if (self.resets.nextPending()) |value| return self.association.sendReconfig(
        value,
        out,
    ) catch |err| return associationError(err);

    return self.association.flush(now_ms, out) catch |err| return associationError(err);
}

/// Resend the outstanding stream reset, for the timer RFC 6525 5.1.1 asks for.
///
/// Param:
/// out - []u8 (at least association.MAX_REPLY_BYTES)
///
/// Return:
/// - ?[]const u8, null when no reset is outstanding
/// - Error.ZixWebrtc_DatachannelPeer_NoSpace, Error.ZixWebrtc_DatachannelPeer_NotEstablished,
///   Error.ZixWebrtc_DatachannelPeer_ProtocolViolation
pub fn retransmitReset(self: *Self, out: []u8) Error!?[]const u8 {
    const value = self.resets.retransmit() orelse return null;

    return self.association.sendReconfig(value, out) catch |err| return associationError(err);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const test_secret: [cookie.SECRET_LEN]u8 = @splat(0x22);
const client_identity: association_mod.Identity = .{
    .tag = 0x11112222,
    .initial_tsn = 1_000,
};
const server_identity: association_mod.Identity = .{
    .tag = 0x33334444,
    .initial_tsn = 5_000,
};
const NOW: u64 = 1_000;

/// Two peers wired to each other in memory, with no DTLS and no socket.
const Fixture = struct {
    client_association: association_mod.Association,
    server_association: association_mod.Association,
    client: Self,
    server: Self,

    fn setUp(self: *Fixture, allocator: std.mem.Allocator) !void {
        self.client_association = try association_mod.Association.init(
            allocator,
            .{},
            test_secret,
            client_identity,
        );
        self.server_association = try association_mod.Association.init(
            allocator,
            .{},
            test_secret,
            server_identity,
        );
        self.client = Self.init(allocator, &self.client_association, .{ .role = .DTLS_CLIENT });
        self.server = Self.init(allocator, &self.server_association, .{ .role = .DTLS_SERVER });
    }

    fn tearDown(self: *Fixture) void {
        self.client.deinit();
        self.server.deinit();
        self.client_association.deinit();
        self.server_association.deinit();
    }

    /// Run the SCTP handshake through both peers.
    fn connect(self: *Fixture) !void {
        var client_out: [association_mod.MAX_REPLY_BYTES]u8 = undefined;
        var server_out: [association_mod.MAX_REPLY_BYTES]u8 = undefined;

        const init_packet = try self.client_association.connect(&client_out);
        const init_ack = (try self.server.handle(init_packet, NOW, &server_out)).reply.?;
        const cookie_echo = (try self.client.handle(init_ack, NOW, &client_out)).reply.?;
        const cookie_ack = (try self.server.handle(cookie_echo, NOW, &server_out)).reply.?;

        _ = try self.client.handle(cookie_ack, NOW, &client_out);
    }

    /// Move everything both sides have queued until neither has anything left.
    fn pump(self: *Fixture) !void {
        var rounds: usize = 0;
        while (rounds < 32) : (rounds += 1) {
            const forward = try step(&self.client, &self.server);
            const backward = try step(&self.server, &self.client);

            if (!forward and !backward) return;
        }
    }

    /// Drain one side's events, sending nothing back.
    fn drain(peer: *Self) !void {
        while (try peer.nextEvent(NOW)) |_| {}
    }

    /// Move one packet from one side to the other, and any immediate answer back.
    fn step(from: *Self, to: *Self) !bool {
        var outbound: [2048]u8 = undefined;
        const datagram = (try from.nextOutbound(NOW, &outbound)) orelse return false;

        var answer: [2048]u8 = undefined;
        const outcome = try to.handle(datagram, NOW, &answer);

        if (outcome.reply) |reply| {
            var back: [2048]u8 = undefined;
            _ = try from.handle(reply, NOW, &back);
        }

        return true;
    }
};

/// Open one channel from the client and bring it all the way up on both sides.
fn openOne(fixture: *Fixture, request: OpenRequest) !u16 {
    const identifier = try fixture.client.openChannel(request, NOW);

    try fixture.pump();
    try Fixture.drain(&fixture.server);
    try fixture.pump();
    try Fixture.drain(&fixture.client);

    return identifier;
}

/// Take the next message event off a peer, failing if the next event is something else.
fn expectMessage(peer: *Self) !Incoming {
    const event = (try peer.nextEvent(NOW)) orelse return error.TestUnexpectedResult;

    return switch (event) {
        .MESSAGE => |message| message,
        else => error.TestUnexpectedResult,
    };
}

test "zix webrtc datachannel: peer openChannel, the client takes the first even identifier" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    try std.testing.expectEqual(
        @as(u16, 0),
        try fixture.client.openChannel(.{ .label = "chat" }, NOW),
    );
    try std.testing.expectEqual(
        @as(u16, 2),
        try fixture.client.openChannel(.{ .label = "files" }, NOW),
    );
}

test "zix webrtc datachannel: peer openChannel, the server takes the first odd identifier" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    try std.testing.expectEqual(
        @as(u16, 1),
        try fixture.server.openChannel(.{ .label = "chat" }, NOW),
    );
}

test "zix webrtc datachannel: peer at, a walk visits every channel and stops at the end" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    _ = try openOne(&fixture, .{ .label = "chat" });
    _ = try openOne(&fixture, .{ .label = "files" });

    // What a fan-out needs: the identifiers of every channel a peer has, without knowing any of
    // them in advance.
    var seen: [2]u16 = undefined;
    var found: usize = 0;

    while (fixture.client.at(found)) |open| : (found += 1) {
        if (found == seen.len) break;

        seen[found] = open.stream_identifier;
    }

    try std.testing.expectEqual(@as(usize, 2), found);
    try std.testing.expectEqual(fixture.client.count(), found);
    try std.testing.expectEqual(@as(u16, 0), seen[0]);
    try std.testing.expectEqual(@as(u16, 2), seen[1]);
    try std.testing.expectEqual(@as(?*channel.Channel, null), fixture.client.at(found));
}

test "zix webrtc datachannel: peer openChannel, an association that is not up refuses" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try std.testing.expectError(
        error.ZixWebrtc_DatachannelPeer_NotEstablished,
        fixture.client.openChannel(.{}, NOW),
    );
}

test "zix webrtc datachannel: peer openChannel, a limit and a lifetime together are refused" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    const refused = fixture.client.openChannel(.{
        .options = .{
            .max_retransmits = 2,
            .max_lifetime_ms = 500,
        },
    }, NOW);

    try std.testing.expectError(
        error.ZixWebrtc_DatachannelPeer_ConflictingReliability,
        refused,
    );
}

test "zix webrtc datachannel: peer openChannel, the offer reaches the peer" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    const identifier = try fixture.client.openChannel(.{
        .label = "chat",
        .protocol = "zix",
    }, NOW);
    try fixture.pump();

    const offered = (try fixture.server.nextEvent(NOW)) orelse return error.TestUnexpectedResult;

    try std.testing.expectEqual(peer_mod.Event{ .CHANNEL_OPEN = identifier }, offered);

    const accepted = fixture.server.find(identifier) orelse return error.TestUnexpectedResult;

    try std.testing.expectEqualStrings("chat", accepted.label);
    try std.testing.expectEqualStrings("zix", accepted.protocol);
    try std.testing.expect(!accepted.opener);

    try fixture.pump();

    const acknowledged = (try fixture.client.nextEvent(
        NOW,
    )) orelse return error.TestUnexpectedResult;

    try std.testing.expectEqual(peer_mod.Event{ .CHANNEL_OPEN = identifier }, acknowledged);

    const opened = fixture.client.find(identifier) orelse return error.TestUnexpectedResult;

    try std.testing.expectEqual(channel.State.OPEN, opened.state);
}

test "zix webrtc datachannel: peer openChannel, the properties survive the offer" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    const identifier = try openOne(&fixture, .{
        .options = .{
            .ordered = false,
            .max_retransmits = 3,
        },
        .priority = @backingInt(dcep.Priority.HIGH),
        .label = "lossy",
    });

    const accepted = fixture.server.find(identifier) orelse return error.TestUnexpectedResult;

    try std.testing.expect(!accepted.options.ordered);
    try std.testing.expectEqual(@as(?u16, 3), accepted.options.max_retransmits);
    try std.testing.expectEqual(@as(u16, 512), accepted.priority);
}

test "zix webrtc datachannel: peer sendMessage, a string arrives as the same string" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    const identifier = try openOne(&fixture, .{ .label = "chat" });

    try fixture.client.sendMessage(identifier, .STRING, "hello", NOW);
    try fixture.pump();

    const message = try expectMessage(&fixture.server);

    try std.testing.expectEqual(identifier, message.stream_identifier);
    try std.testing.expectEqual(payload.Kind.STRING, message.kind);
    try std.testing.expectEqualStrings("hello", message.payload);
}

test "zix webrtc datachannel: peer sendMessage, binary keeps its kind" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    const identifier = try openOne(&fixture, .{});

    try fixture.client.sendMessage(identifier, .BINARY, &.{ 0x00, 0xFF, 0x10 }, NOW);
    try fixture.pump();

    const message = try expectMessage(&fixture.server);

    try std.testing.expectEqual(payload.Kind.BINARY, message.kind);
    try std.testing.expectEqualSlices(u8, &.{ 0x00, 0xFF, 0x10 }, message.payload);
}

test "zix webrtc datachannel: peer sendMessage, an empty message arrives empty" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    const identifier = try openOne(&fixture, .{});

    try fixture.client.sendMessage(identifier, .STRING, "", NOW);
    try fixture.pump();

    const message = try expectMessage(&fixture.server);

    try std.testing.expectEqual(payload.Kind.STRING, message.kind);
    try std.testing.expectEqual(@as(usize, 0), message.payload.len);
}

test "zix webrtc datachannel: peer sendMessage, a message past one packet is rebuilt whole" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    const identifier = try openOne(&fixture, .{});

    var large: [4_000]u8 = undefined;
    for (&large, 0..) |*byte, index| byte.* = @truncate(index);

    try fixture.client.sendMessage(identifier, .BINARY, &large, NOW);
    try fixture.pump();

    const message = try expectMessage(&fixture.server);

    try std.testing.expectEqualSlices(u8, &large, message.payload);
}

test "zix webrtc datachannel: peer sendMessage, a message echoes back over the same channel" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    const identifier = try openOne(&fixture, .{ .label = "echo" });

    try fixture.client.sendMessage(identifier, .STRING, "ping", NOW);
    try fixture.pump();

    const arrived = try expectMessage(&fixture.server);
    try fixture.server.sendMessage(
        arrived.stream_identifier,
        arrived.kind,
        arrived.payload,
        NOW,
    );
    try fixture.pump();

    const echoed = try expectMessage(&fixture.client);

    try std.testing.expectEqualStrings("ping", echoed.payload);
}

test "zix webrtc datachannel: peer sendMessage, an unknown channel is refused" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    try std.testing.expectError(
        error.ZixWebrtc_DatachannelPeer_NoSuchChannel,
        fixture.client.sendMessage(4, .STRING, "x", NOW),
    );
}

test "zix webrtc datachannel: peer sendMessage, a closing channel takes nothing more" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    const identifier = try openOne(&fixture, .{});
    try fixture.client.closeChannel(identifier);

    try std.testing.expectError(
        error.ZixWebrtc_DatachannelPeer_ChannelClosed,
        fixture.client.sendMessage(identifier, .STRING, "x", NOW),
    );
}

test "zix webrtc datachannel: peer closeChannel, both sides end up closed" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    const identifier = try openOne(&fixture, .{ .label = "chat" });

    try fixture.client.closeChannel(identifier);
    try fixture.pump();

    const client_event = (try fixture.client.nextEvent(
        NOW,
    )) orelse return error.TestUnexpectedResult;
    const server_event = (try fixture.server.nextEvent(
        NOW,
    )) orelse return error.TestUnexpectedResult;

    try std.testing.expectEqual(peer_mod.Event{ .CHANNEL_CLOSED = identifier }, client_event);
    try std.testing.expectEqual(peer_mod.Event{ .CHANNEL_CLOSED = identifier }, server_event);
    try std.testing.expectEqual(@as(usize, 0), fixture.client.count());
    try std.testing.expectEqual(@as(usize, 0), fixture.server.count());
}

test "zix webrtc datachannel: peer closeChannel, the identifier is reused after the close" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    const identifier = try openOne(&fixture, .{});

    try fixture.client.closeChannel(identifier);
    try fixture.pump();
    try Fixture.drain(&fixture.client);

    try std.testing.expectEqual(identifier, try fixture.client.openChannel(.{}, NOW));
}

test "zix webrtc datachannel: peer closeChannel, the outgoing sequence restarts at zero" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    const identifier = try openOne(&fixture, .{});

    try fixture.client.sendMessage(identifier, .STRING, "one", NOW);
    try fixture.pump();
    try Fixture.drain(&fixture.server);

    try std.testing.expect(fixture.client_association.next_sequence[identifier] > 0);

    try fixture.client.closeChannel(identifier);
    try fixture.pump();

    try std.testing.expectEqual(
        @as(u16, 0),
        fixture.client_association.next_sequence[identifier],
    );
}

test "zix webrtc datachannel: peer closeChannel, an unknown channel is refused" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    try std.testing.expectError(
        error.ZixWebrtc_DatachannelPeer_NoSuchChannel,
        fixture.client.closeChannel(6),
    );
}

test "zix webrtc datachannel: peer closeChannel, the peer closing it reaches the same place" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    const identifier = try openOne(&fixture, .{});

    try fixture.server.closeChannel(identifier);
    try fixture.pump();

    const client_event = (try fixture.client.nextEvent(
        NOW,
    )) orelse return error.TestUnexpectedResult;
    const server_event = (try fixture.server.nextEvent(
        NOW,
    )) orelse return error.TestUnexpectedResult;

    try std.testing.expectEqual(peer_mod.Event{ .CHANNEL_CLOSED = identifier }, client_event);
    try std.testing.expectEqual(peer_mod.Event{ .CHANNEL_CLOSED = identifier }, server_event);
    try std.testing.expectEqual(@as(usize, 0), fixture.server.count());
}

test "zix webrtc datachannel: peer closeChannel, in flight data is delivered first" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    const identifier = try openOne(&fixture, .{ .label = "chat" });

    // The message and the reset are asked for together, and the reset is what goes out first,
    // so the peer has to hold it until the message it is ahead of arrives.
    try fixture.client.sendMessage(identifier, .STRING, "last", NOW);
    try fixture.client.closeChannel(identifier);
    try fixture.pump();

    const message = try expectMessage(&fixture.server);

    try std.testing.expectEqualStrings("last", message.payload);

    // The order is the whole point: the close is only reported once nothing is left in front
    // of it.
    const closed = (try fixture.server.nextEvent(NOW)) orelse return error.TestUnexpectedResult;

    try std.testing.expectEqual(peer_mod.Event{ .CHANNEL_CLOSED = identifier }, closed);

    try Fixture.drain(&fixture.client);
    try std.testing.expectEqual(@as(usize, 0), fixture.client.count());
}

test "zix webrtc datachannel: peer closeChannel, a reset ahead of its data is held" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    const identifier = try openOne(&fixture, .{});

    try fixture.client.sendMessage(identifier, .STRING, "last", NOW);
    try fixture.client.closeChannel(identifier);

    // The reset goes out before the data it is ahead of, because a RE-CONFIG carries no TSN.
    var wire: [2048]u8 = undefined;
    const reset_packet = (try fixture.client.nextOutbound(
        NOW,
        &wire,
    )) orelse return error.TestUnexpectedResult;

    var reply: [2048]u8 = undefined;
    _ = try fixture.server.handle(reset_packet, NOW, &reply);

    const held = fixture.server.find(identifier) orelse return error.TestUnexpectedResult;

    try std.testing.expectEqual(channel.State.OPEN, held.state);

    try fixture.pump();

    const message = try expectMessage(&fixture.server);

    try std.testing.expectEqualStrings("last", message.payload);
}

test "zix webrtc datachannel: peer, a channel the peer opens on the wrong half is refused" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    // Identifier 1 belongs to the server, so an offer from the client on it is not one the
    // server may take (RFC 8832 6).
    var body: [peer_mod.MAX_OPEN_BYTES]u8 = undefined;
    const offer = try dcep.writeOpen(&body, .{
        .channel_type = .RELIABLE,
        .priority = 256,
        .reliability_parameter = 0,
        .label = "wrong",
        .protocol = "",
    });

    try fixture.client_association.sendMessage(1, offer, .{
        .payload_protocol = @backingInt(payload.Identifier.DCEP),
    }, NOW);
    try fixture.pump();

    try std.testing.expect((try fixture.server.nextEvent(NOW)) == null);
    try std.testing.expectEqual(@as(usize, 0), fixture.server.count());
}

test "zix webrtc datachannel: peer, user data on a stream with no channel is not delivered" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    try fixture.client_association.sendMessage(0, "stray", .{
        .payload_protocol = @backingInt(payload.Identifier.STRING),
    }, NOW);
    try fixture.pump();

    try std.testing.expect((try fixture.server.nextEvent(NOW)) == null);
}

test "zix webrtc datachannel: peer, an unknown payload identifier closes the channel" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    const identifier = try openOne(&fixture, .{});

    // 52 is the deprecated binary partial identifier, which RFC 8831 6.6 says to close on.
    try fixture.client_association.sendMessage(
        identifier,
        "x",
        .{ .payload_protocol = 52 },
        NOW,
    );
    try fixture.pump();

    try std.testing.expect((try fixture.server.nextEvent(NOW)) == null);

    const found = fixture.server.find(identifier) orelse return error.TestUnexpectedResult;

    try std.testing.expect(!found.isSendable());
}

test "zix webrtc datachannel: peer, an unreadable offer is not acknowledged" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    // A DATA_CHANNEL_OPEN whose label length runs past the message.
    var body: [dcep.OPEN_FIXED_LEN]u8 = .{
        0x03, 0x00, 0x01, 0x00,
        0x00, 0x00, 0x00, 0x00,
        0x00, 0x20, 0x00, 0x00,
    };

    try fixture.client_association.sendMessage(0, &body, .{
        .payload_protocol = @backingInt(payload.Identifier.DCEP),
    }, NOW);
    try fixture.pump();

    try std.testing.expect((try fixture.server.nextEvent(NOW)) == null);
    try std.testing.expectEqual(@as(usize, 0), fixture.server.count());
}

test "zix webrtc datachannel: peer, the same identifier offered twice is refused" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    const identifier = try openOne(&fixture, .{ .label = "first" });

    var body: [peer_mod.MAX_OPEN_BYTES]u8 = undefined;
    const offer = try dcep.writeOpen(&body, .{
        .channel_type = .RELIABLE,
        .priority = 256,
        .reliability_parameter = 0,
        .label = "second",
        .protocol = "",
    });

    try fixture.client_association.sendMessage(identifier, offer, .{
        .payload_protocol = @backingInt(payload.Identifier.DCEP),
    }, NOW);
    try fixture.pump();

    try std.testing.expect((try fixture.server.nextEvent(NOW)) == null);

    const found = fixture.server.find(identifier) orelse return error.TestUnexpectedResult;

    try std.testing.expectEqualStrings("first", found.label);
}

test "zix webrtc datachannel: peer, the channel ceiling stops a peer" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    fixture.server.channels.limits.max_channels = 1;

    try fixture.connect();

    _ = try openOne(&fixture, .{ .label = "first" });
    _ = try fixture.client.openChannel(.{ .label = "second" }, NOW);

    try fixture.pump();
    try Fixture.drain(&fixture.server);

    try std.testing.expectEqual(@as(usize, 1), fixture.server.count());
}

test "zix webrtc datachannel: peer retransmitReset, nothing outstanding sends nothing" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    var out: [association_mod.MAX_REPLY_BYTES]u8 = undefined;

    try std.testing.expect((try fixture.client.retransmitReset(&out)) == null);
}

test "zix webrtc datachannel: peer retransmitReset, an outstanding reset can be sent again" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    const identifier = try openOne(&fixture, .{});
    try fixture.client.closeChannel(identifier);

    var out: [2048]u8 = undefined;
    _ = try fixture.client.nextOutbound(NOW, &out);

    try std.testing.expect((try fixture.client.retransmitReset(&out)) != null);
}

test "zix webrtc datachannel: peer, two channels carry their own messages" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    const chat = try openOne(&fixture, .{ .label = "chat" });
    const files = try openOne(&fixture, .{ .label = "files" });

    try fixture.client.sendMessage(chat, .STRING, "talk", NOW);
    try fixture.client.sendMessage(files, .BINARY, &.{0xAB}, NOW);
    try fixture.pump();

    // Each payload is read before the next event is asked for, which is as long as it lives.
    const first = try expectMessage(&fixture.server);

    try std.testing.expectEqual(chat, first.stream_identifier);
    try std.testing.expectEqualStrings("talk", first.payload);

    const second = try expectMessage(&fixture.server);

    try std.testing.expectEqual(files, second.stream_identifier);
    try std.testing.expectEqualSlices(u8, &.{0xAB}, second.payload);
}

test "zix webrtc datachannel: peer, both sides opening at once do not collide" {
    var fixture: Fixture = undefined;
    try fixture.setUp(std.testing.allocator);
    defer fixture.tearDown();

    try fixture.connect();

    const from_client = try fixture.client.openChannel(.{ .label = "down" }, NOW);
    const from_server = try fixture.server.openChannel(.{ .label = "up" }, NOW);

    try fixture.pump();
    try Fixture.drain(&fixture.client);
    try Fixture.drain(&fixture.server);
    try fixture.pump();

    // The role split is the whole reason these are two channels and not one broken one.
    try std.testing.expectEqual(@as(u16, 0), from_client);
    try std.testing.expectEqual(@as(u16, 1), from_server);
    try std.testing.expectEqual(@as(usize, 2), fixture.client.count());
    try std.testing.expectEqual(@as(usize, 2), fixture.server.count());
}

