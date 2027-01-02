//! ZIX Webrtc datachannel channel Channel
//!
//! ### file: src/zix/udp/webrtc/datachannel/channel/Channel.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One data channel.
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
const Fields = @import("Fields.zig");
const Options = @import("Options.zig");
const State = @import("state.zig").State;
const send_queue = @import("../../sctp/send_queue.zig");

// --------------------------------------------------------- //
// Fields:

stream_identifier: u16,
state: State,
options: Options,
priority: u16,
/// Owned, freed by `deinit`.
label: []const u8,
/// Owned, freed by `deinit`.
protocol: []const u8,
opener: bool,
/// Whether anything at all has arrived on the channel, which is what releases unordered
/// sending (RFC 8832 6).
peer_heard: bool,
/// Whether the reset of this endpoint's outgoing stream has finished.
outgoing_reset_done: bool,
/// Whether the peer's reset of its outgoing stream has been seen.
incoming_reset_done: bool,
/// Whether the reset that closes this channel has already been asked for.
reset_requested: bool,

const Self = @This();

// --------------------------------------------------------- //
// Private:

fn allocError(err: std.mem.Allocator.Error) InitError {
    @branchHint(.cold);

    return switch (err) {
        error.OutOfMemory => InitError.ZixWebrtc_DatachannelChannel_OutOfMemory,
    };
}

/// Move to CLOSED once both directions have been reset.
fn settle(self: *Self) void {
    if (!self.outgoing_reset_done) return;
    if (!self.incoming_reset_done) return;

    self.state = .CLOSED;
}

// --------------------------------------------------------- //
// Public:

/// What `init` can raise.
pub const InitError = error{
    /// The allocator has no memory left.
    ZixWebrtc_DatachannelChannel_OutOfMemory,
};

pub const Error = InitError;

/// Build a channel, copying its label and protocol.
///
/// Note:
/// - A channel this endpoint opened starts CONNECTING, and one the peer opened is usable at
///   once, because the DATA_CHANNEL_OPEN that created it is the whole handshake
///   (RFC 8832 6).
///
/// Param:
/// allocator - std.mem.Allocator (must reclaim, `deinit` frees the two copies)
/// fields - Fields
///
/// Return:
/// - Channel
/// - Error.ZixWebrtc_DatachannelChannel_OutOfMemory
pub fn init(allocator: std.mem.Allocator, fields: Fields) InitError!Self {
    const label = allocator.dupe(u8, fields.label) catch |err| return allocError(err);
    errdefer allocator.free(label);

    const protocol = allocator.dupe(u8, fields.protocol) catch |err| return allocError(err);

    return .{
        .stream_identifier = fields.stream_identifier,
        .state = if (fields.opener) .CONNECTING else .OPEN,
        .options = fields.options,
        .priority = fields.priority,
        .label = label,
        .protocol = protocol,
        .opener = fields.opener,
        .peer_heard = !fields.opener,
        .outgoing_reset_done = false,
        .incoming_reset_done = false,
        .reset_requested = false,
    };
}

/// Free the label and protocol copies.
///
/// Param:
/// allocator - std.mem.Allocator (the one `init` was given)
///
/// Return:
/// - void
pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
    allocator.free(self.label);
    allocator.free(self.protocol);
}

/// Something arrived from the peer on this channel.
///
/// Note:
/// - A DATA_CHANNEL_ACK and an ordinary message both count. Either one proves the peer knows
///   the channel exists, which is all the handshake was for (RFC 8832 6).
///
/// Return:
/// - void
pub fn noteHeardFromPeer(self: *Self) void {
    self.peer_heard = true;

    if (self.state == .CONNECTING) self.state = .OPEN;
}

/// Whether the next message has to go out ordered.
///
/// Return:
/// - bool
pub fn sendOrdered(self: Self) bool {
    return self.options.ordered or !self.peer_heard;
}

/// Whether messages may still be handed over.
///
/// Return:
/// - bool
pub fn isSendable(self: Self) bool {
    return switch (self.state) {
        .CONNECTING, .OPEN => true,
        .CLOSING, .CLOSED => false,
    };
}

/// How hard the send queue should try for a message handed over now.
///
/// Param:
/// now_ms - u64 (monotonic milliseconds)
///
/// Return:
/// - send_queue.Reliability
pub fn reliability(self: Self, now_ms: u64) send_queue.Reliability {
    if (self.options.max_retransmits) |limit| return .{ .max_retransmits = limit };

    // The lifetime is counted from this moment, so the deadline is only knowable here.
    if (self.options.max_lifetime_ms) |lifetime| return .{ .expires_ms = now_ms + lifetime };

    return .{};
}

/// Start closing, whoever asked for it.
///
/// Return:
/// - void
pub fn beginClosing(self: *Self) void {
    if (self.state == .CLOSED) return;

    self.state = .CLOSING;
}

/// Ask for the close, or ask for it again after one the peer refused.
///
/// Note:
/// - Re-arming is what lets a refused close be retried. A close already carried out in this
///   direction is left alone, because asking twice would reset a stream back to zero that
///   the peer is already using again.
///
/// Return:
/// - void
pub fn requestClose(self: *Self) void {
    self.beginClosing();

    if (!self.outgoing_reset_done) self.reset_requested = false;
}

/// This endpoint's outgoing stream has been reset.
///
/// Return:
/// - void
pub fn noteOutgoingReset(self: *Self) void {
    self.outgoing_reset_done = true;
    self.beginClosing();
    self.settle();
}

/// The peer has reset its outgoing stream, so nothing more will arrive.
///
/// Return:
/// - void
pub fn noteIncomingReset(self: *Self) void {
    self.incoming_reset_done = true;
    self.beginClosing();
    self.settle();
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc datachannel: channel init, an opened channel starts connecting" {
    var opened = try Self.init(std.testing.allocator, .{
        .stream_identifier = 0,
        .opener = true,
    });
    defer opened.deinit(std.testing.allocator);

    try std.testing.expectEqual(State.CONNECTING, opened.state);
    try std.testing.expect(!opened.peer_heard);
}

test "zix webrtc datachannel: channel init, an accepted channel is open at once" {
    var accepted = try Self.init(std.testing.allocator, .{
        .stream_identifier = 1,
        .opener = false,
    });
    defer accepted.deinit(std.testing.allocator);

    // The DATA_CHANNEL_OPEN that created it already came from the peer, so there is nothing
    // left to wait for.
    try std.testing.expectEqual(State.OPEN, accepted.state);
    try std.testing.expect(accepted.peer_heard);
}

test "zix webrtc datachannel: channel init, the label and protocol are copied" {
    var label: [4]u8 = .{ 'c', 'h', 'a', 't' };

    var opened = try Self.init(std.testing.allocator, .{
        .stream_identifier = 0,
        .label = &label,
        .protocol = "zix",
        .opener = true,
    });
    defer opened.deinit(std.testing.allocator);

    label[0] = 'x';

    try std.testing.expectEqualStrings("chat", opened.label);
    try std.testing.expectEqualStrings("zix", opened.protocol);
}

test "zix webrtc datachannel: channel noteHeardFromPeer, a connecting channel opens" {
    var opened = try Self.init(std.testing.allocator, .{
        .stream_identifier = 0,
        .opener = true,
    });
    defer opened.deinit(std.testing.allocator);

    opened.noteHeardFromPeer();

    try std.testing.expectEqual(State.OPEN, opened.state);
}

test "zix webrtc datachannel: channel noteHeardFromPeer, a closing channel does not reopen" {
    var opened = try Self.init(std.testing.allocator, .{
        .stream_identifier = 0,
        .opener = true,
    });
    defer opened.deinit(std.testing.allocator);

    opened.beginClosing();
    opened.noteHeardFromPeer();

    try std.testing.expectEqual(State.CLOSING, opened.state);
}

test "zix webrtc datachannel: channel sendOrdered, ordered until the peer answers" {
    var opened = try Self.init(std.testing.allocator, .{
        .stream_identifier = 0,
        .options = .{ .ordered = false },
        .opener = true,
    });
    defer opened.deinit(std.testing.allocator);

    try std.testing.expect(opened.sendOrdered());

    opened.noteHeardFromPeer();

    try std.testing.expect(!opened.sendOrdered());
}

test "zix webrtc datachannel: channel sendOrdered, an ordered channel always sends ordered" {
    var opened = try Self.init(std.testing.allocator, .{
        .stream_identifier = 0,
        .opener = true,
    });
    defer opened.deinit(std.testing.allocator);

    try std.testing.expect(opened.sendOrdered());

    opened.noteHeardFromPeer();

    try std.testing.expect(opened.sendOrdered());
}

test "zix webrtc datachannel: channel reliability, a reliable channel asks for no limit" {
    var opened = try Self.init(std.testing.allocator, .{
        .stream_identifier = 0,
        .opener = true,
    });
    defer opened.deinit(std.testing.allocator);

    const limits = opened.reliability(1_000);

    try std.testing.expectEqual(@as(?u16, null), limits.max_retransmits);
    try std.testing.expectEqual(@as(?u64, null), limits.expires_ms);
}

test "zix webrtc datachannel: channel reliability, a lifetime becomes a deadline" {
    var opened = try Self.init(std.testing.allocator, .{
        .stream_identifier = 0,
        .options = .{ .max_lifetime_ms = 500 },
        .opener = true,
    });
    defer opened.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(?u64, 1_500), opened.reliability(1_000).expires_ms);
    try std.testing.expectEqual(@as(?u64, 9_500), opened.reliability(9_000).expires_ms);
}

test "zix webrtc datachannel: channel reliability, a retransmission limit is passed through" {
    var opened = try Self.init(std.testing.allocator, .{
        .stream_identifier = 0,
        .options = .{ .max_retransmits = 3 },
        .opener = true,
    });
    defer opened.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(?u16, 3), opened.reliability(1_000).max_retransmits);
}

test "zix webrtc datachannel: channel requestClose, asking twice re-arms the request" {
    var opened = try Self.init(std.testing.allocator, .{
        .stream_identifier = 0,
        .opener = true,
    });
    defer opened.deinit(std.testing.allocator);

    opened.requestClose();
    opened.reset_requested = true;
    opened.requestClose();

    try std.testing.expectEqual(State.CLOSING, opened.state);
    try std.testing.expect(!opened.reset_requested);
}

test "zix webrtc datachannel: channel requestClose, a reset done is not repeated" {
    var opened = try Self.init(std.testing.allocator, .{
        .stream_identifier = 0,
        .opener = true,
    });
    defer opened.deinit(std.testing.allocator);

    opened.reset_requested = true;
    opened.noteOutgoingReset();
    opened.requestClose();

    try std.testing.expect(opened.reset_requested);
}

test "zix webrtc datachannel: channel closing, one direction alone leaves it closing" {
    var opened = try Self.init(std.testing.allocator, .{
        .stream_identifier = 0,
        .opener = true,
    });
    defer opened.deinit(std.testing.allocator);

    opened.noteOutgoingReset();

    try std.testing.expectEqual(State.CLOSING, opened.state);
    try std.testing.expect(!opened.isSendable());
}

test "zix webrtc datachannel: channel closing, both directions close it" {
    var opened = try Self.init(std.testing.allocator, .{
        .stream_identifier = 0,
        .opener = true,
    });
    defer opened.deinit(std.testing.allocator);

    opened.noteOutgoingReset();
    opened.noteIncomingReset();

    try std.testing.expectEqual(State.CLOSED, opened.state);
}

test "zix webrtc datachannel: channel closing, the peer starting it reaches the same place" {
    var opened = try Self.init(std.testing.allocator, .{
        .stream_identifier = 0,
        .opener = true,
    });
    defer opened.deinit(std.testing.allocator);

    opened.noteIncomingReset();

    try std.testing.expectEqual(State.CLOSING, opened.state);

    opened.noteOutgoingReset();

    try std.testing.expectEqual(State.CLOSED, opened.state);
}

