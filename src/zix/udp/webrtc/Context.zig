//! ZIX Webrtc Context
//!
//! ### file: src/zix/udp/webrtc/Context.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What a handler answers through.
//!
//! ### note:
//!
//! - Built fresh for every handler call and never outlives it, so nothing here is worth keeping
//!   a pointer to.
//!
//! Usage:
//! ```zig
//! fn onEvent(event: zix.Webrtc.Event, ctx: *zix.Webrtc.Context) !void {
//!     switch (event) {
//!         .MESSAGE => |message| try ctx.send(message.channel, message.kind, message.payload),
//!         else => {},
//!     }
//! }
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
const association = @import("sctp/association.zig");
const Kind = @import("datachannel/payload.zig").Kind;
const OpenRequest = @import("datachannel/peer/OpenRequest.zig");
const datachannel = @import("datachannel/peer.zig");
const fanout_mod = @import("fanout.zig");

const IpAddress = std.Io.net.IpAddress;

// --------------------------------------------------------- //
// Fields:

/// Borrowed from the connection this event came from.
channels: *datachannel.Peer,
/// Where the peer sits, so a handler can tell one from another.
address: IpAddress,
/// The engine's clock reading for this call, in monotonic milliseconds.
now_ms: u64,
/// How a broadcast reaches the worker's other peers. Null when there is no worker behind this
/// context, which is a caller driving one connection on its own, and then a broadcast has
/// nobody to reach and says so.
fanout: ?fanout_mod.Sink = null,

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// Map a Peer error onto the same condition of this module.
fn peerError(err: datachannel.Peer.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_DatachannelPeer_BadLength => Error.ZixWebrtc_Context_BadLength,
        error.ZixWebrtc_DatachannelPeer_BadStreamIdentifier => {
            return Error.ZixWebrtc_Context_BadStreamIdentifier;
        },
        error.ZixWebrtc_DatachannelPeer_ChannelClosed => Error.ZixWebrtc_Context_ChannelClosed,
        error.ZixWebrtc_DatachannelPeer_ConflictingReliability => {
            return Error.ZixWebrtc_Context_ConflictingReliability;
        },
        error.ZixWebrtc_DatachannelPeer_FieldTooLong => Error.ZixWebrtc_Context_FieldTooLong,
        error.ZixWebrtc_DatachannelPeer_MessageTooLarge => {
            return Error.ZixWebrtc_Context_MessageTooLarge;
        },
        error.ZixWebrtc_DatachannelPeer_NoSpace => Error.ZixWebrtc_Context_NoSpace,
        error.ZixWebrtc_DatachannelPeer_NoStreamAvailable => {
            return Error.ZixWebrtc_Context_NoStreamAvailable;
        },
        error.ZixWebrtc_DatachannelPeer_NoSuchChannel => Error.ZixWebrtc_Context_NoSuchChannel,
        error.ZixWebrtc_DatachannelPeer_NoUserData => Error.ZixWebrtc_Context_NoUserData,
        error.ZixWebrtc_DatachannelPeer_NotEstablished => Error.ZixWebrtc_Context_NotEstablished,
        error.ZixWebrtc_DatachannelPeer_OutOfMemory => Error.ZixWebrtc_Context_OutOfMemory,
        error.ZixWebrtc_DatachannelPeer_ProtocolViolation => {
            return Error.ZixWebrtc_Context_ProtocolViolation;
        },
        error.ZixWebrtc_DatachannelPeer_StreamInUse => Error.ZixWebrtc_Context_StreamInUse,
        error.ZixWebrtc_DatachannelPeer_TooManyChannels => {
            return Error.ZixWebrtc_Context_TooManyChannels;
        },
        error.ZixWebrtc_DatachannelPeer_Truncated => Error.ZixWebrtc_Context_Truncated,
        error.ZixWebrtc_DatachannelPeer_UnknownChannelType => {
            return Error.ZixWebrtc_Context_UnknownChannelType;
        },
        error.ZixWebrtc_DatachannelPeer_UnknownMessageType => {
            return Error.ZixWebrtc_Context_UnknownMessageType;
        },
    };
}

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// A parameter length below the parameter header size.
    ZixWebrtc_Context_BadLength,
    /// The identifier belongs to the other side, or is outside what the association negotiated.
    ZixWebrtc_Context_BadStreamIdentifier,
    /// The channel is closing or already closed.
    ZixWebrtc_Context_ChannelClosed,
    /// A retransmission limit and a lifetime were both asked for.
    ZixWebrtc_Context_ConflictingReliability,
    /// A label or protocol longer than this endpoint accepts.
    ZixWebrtc_Context_FieldTooLong,
    /// A message grew past the reassembly limit.
    ZixWebrtc_Context_MessageTooLarge,
    /// The output buffer is too small for the reply that had to go out.
    ZixWebrtc_Context_NoSpace,
    /// Every identifier this endpoint owns is taken.
    ZixWebrtc_Context_NoStreamAvailable,
    /// No channel on that stream identifier.
    ZixWebrtc_Context_NoSuchChannel,
    /// A DATA chunk must carry at least one byte.
    ZixWebrtc_Context_NoUserData,
    /// Sending is not possible in the current state.
    ZixWebrtc_Context_NotEstablished,
    /// The allocator has no memory left.
    ZixWebrtc_Context_OutOfMemory,
    /// The peer did something the protocol does not allow.
    ZixWebrtc_Context_ProtocolViolation,
    /// A channel already sits on that identifier.
    ZixWebrtc_Context_StreamInUse,
    /// The channel table is at its ceiling.
    ZixWebrtc_Context_TooManyChannels,
    /// A parameter region that ends mid-parameter.
    ZixWebrtc_Context_Truncated,
    /// A channel type outside the six RFC 8832 5.1 defines.
    ZixWebrtc_Context_UnknownChannelType,
    /// A DCEP message type this endpoint does not implement.
    ZixWebrtc_Context_UnknownMessageType,
};

/// Send a message on an open channel.
///
/// Note:
/// - The bytes are copied into the send queue, so the caller's buffer may be reused at once.
/// - This queues. The packet leaves on the engine's next flush, which is the same loop pass.
///
/// Param:
/// stream_identifier - u16 (which channel)
/// kind - Kind
/// bytes - []const u8 (copied)
///
/// Return:
/// - void
/// - Error.ZixWebrtc_Context_NoSuchChannel, Error.ZixWebrtc_Context_ChannelClosed when the
///   channel is not usable
/// - Error.ZixWebrtc_Context_NotEstablished, Error.ZixWebrtc_Context_NoSpace,
///   Error.ZixWebrtc_Context_OutOfMemory
pub fn send(
    self: *Self,
    stream_identifier: u16,
    kind: Kind,
    bytes: []const u8,
) Error!void {
    return self.channels.sendMessage(
        stream_identifier,
        kind,
        bytes,
        self.now_ms,
    ) catch |err| peerError(err);
}

/// Send a message to every peer but this one.
///
/// Note:
/// - It goes on every open channel each of those peers has, and leaves on the same flush as a
///   reply to this peer would.
/// - The reach is the peers of ONE worker: all of them under `.ASYNC`, and the share this core
///   was given under `.EPOLL` and `.URING`, where the kernel puts a peer on a worker by its
///   address. A room that has to be whole belongs on `.ASYNC`.
/// - A peer that cannot take it is skipped rather than raised, so one full send queue never
///   costs everybody else the message. The count says how many took it.
///
/// Param:
/// kind - Kind
/// bytes - []const u8 (copied)
///
/// Return:
/// - usize (how many peers took it, zero when this peer is alone)
pub fn broadcast(self: *Self, kind: Kind, bytes: []const u8) usize {
    const sink = self.fanout orelse return 0;

    return sink.broadcast(self.address, self.now_ms, kind, bytes);
}

/// Open a channel from this side.
///
/// Note:
/// - The identifier comes back at once, and the channel is only usable once the peer answers,
///   which arrives as CHANNEL_OPEN.
///
/// Param:
/// request - OpenRequest
///
/// Return:
/// - u16 (the stream identifier the channel took)
/// - Error.ZixWebrtc_Context_NoStreamAvailable, Error.ZixWebrtc_Context_TooManyChannels,
///   Error.ZixWebrtc_Context_NotEstablished
pub fn openChannel(self: *Self, request: OpenRequest) Error!u16 {
    return self.channels.openChannel(request, self.now_ms) catch |err| peerError(err);
}

/// Start closing a channel.
///
/// Note:
/// - Takes two stream resets, one each way (RFC 8831 6.7), so the identifier is only free
///   again when CHANNEL_CLOSED arrives for it.
///
/// Param:
/// stream_identifier - u16
///
/// Return:
/// - void
/// - Error.ZixWebrtc_Context_NoSuchChannel
pub fn close(self: *Self, stream_identifier: u16) Error!void {
    return self.channels.closeChannel(stream_identifier) catch |err| peerError(err);
}

/// How many channels this peer has.
pub fn channelCount(self: *const Self) usize {
    return self.channels.count();
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const TEST_ADDRESS: IpAddress = .{ .ip4 = .{
    .bytes = .{ 127, 0, 0, 1 },
    .port = 9083,
} };

/// One association plus the channels over it, which is the least a Context needs behind it.
const TestPeer = struct {
    sctp: association.Association,
    channels: datachannel.Peer,

    fn init(allocator: std.mem.Allocator) !*TestPeer {
        const peer = try allocator.create(TestPeer);

        peer.sctp = try association.Association.init(allocator, .{}, @splat(0x11), .{
            .tag = 1,
            .initial_tsn = 1,
        });
        peer.channels = datachannel.Peer.init(allocator, &peer.sctp, .{ .role = .DTLS_SERVER });

        return peer;
    }

    fn deinit(self: *TestPeer, allocator: std.mem.Allocator) void {
        self.channels.deinit();
        self.sctp.deinit();
        allocator.destroy(self);
    }
};

test "zix webrtc: Context, a send before the association is up is refused" {
    const peer = try TestPeer.init(std.testing.allocator);
    defer peer.deinit(std.testing.allocator);

    var ctx: Self = .{
        .channels = &peer.channels,
        .address = TEST_ADDRESS,
        .now_ms = 1000,
    };

    try std.testing.expectError(
        error.ZixWebrtc_Context_NoSuchChannel,
        ctx.send(1, .STRING, "hello"),
    );
    try std.testing.expectError(error.ZixWebrtc_Context_NoSuchChannel, ctx.close(1));
    try std.testing.expectEqual(@as(usize, 0), ctx.channelCount());
}

test "zix webrtc: Context, opening a channel needs an established association" {
    const peer = try TestPeer.init(std.testing.allocator);
    defer peer.deinit(std.testing.allocator);

    var ctx: Self = .{
        .channels = &peer.channels,
        .address = TEST_ADDRESS,
        .now_ms = 1000,
    };

    try std.testing.expectError(
        error.ZixWebrtc_Context_NotEstablished,
        ctx.openChannel(.{ .label = "chat" }),
    );
}

test "zix webrtc: Context, the address and clock are carried through untouched" {
    const peer = try TestPeer.init(std.testing.allocator);
    defer peer.deinit(std.testing.allocator);

    const ctx: Self = .{
        .channels = &peer.channels,
        .address = TEST_ADDRESS,
        .now_ms = 4242,
    };

    try std.testing.expect(ctx.address.eql(&TEST_ADDRESS));
    try std.testing.expectEqual(@as(u64, 4242), ctx.now_ms);
}

test "zix webrtc: Context, a broadcast with no worker behind it reaches nobody" {
    const peer = try TestPeer.init(std.testing.allocator);
    defer peer.deinit(std.testing.allocator);

    // A caller driving one connection by hand has no other peers, so this answers zero rather
    // than needing a worker that is not there.
    var ctx: Self = .{
        .channels = &peer.channels,
        .address = TEST_ADDRESS,
        .now_ms = 1000,
    };

    try std.testing.expectEqual(@as(usize, 0), ctx.broadcast(.STRING, "nobody home"));
}

test "zix webrtc: Context, a broadcast hands the worker this peer's address and clock" {
    const peer = try TestPeer.init(std.testing.allocator);
    defer peer.deinit(std.testing.allocator);

    const Reached = struct {
        var from: ?IpAddress = null;
        var at_ms: u64 = 0;
        var kind: Kind = .STRING;
        var bytes: []const u8 = &.{};

        fn deliver(
            _: *anyopaque,
            sender: IpAddress,
            now_ms: u64,
            sent: Kind,
            payload_bytes: []const u8,
        ) usize {
            from = sender;
            at_ms = now_ms;
            kind = sent;
            bytes = payload_bytes;

            return 2;
        }
    };

    var worker: usize = 0;
    var ctx: Self = .{
        .channels = &peer.channels,
        .address = TEST_ADDRESS,
        .now_ms = 7000,
        .fanout = .{
            .worker = @ptrCast(&worker),
            .deliver = Reached.deliver,
        },
    };

    try std.testing.expectEqual(@as(usize, 2), ctx.broadcast(.BINARY, "to the room"));
    try std.testing.expect(Reached.from.?.eql(&TEST_ADDRESS));
    try std.testing.expectEqual(@as(u64, 7000), Reached.at_ms);
    try std.testing.expectEqual(Kind.BINARY, Reached.kind);
    try std.testing.expectEqualStrings("to the room", Reached.bytes);
}

