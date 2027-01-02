//! ZIX Webrtc datachannel registry Registry
//!
//! ### file: src/zix/udp/webrtc/datachannel/registry/Registry.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The channels on one association.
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
const Limits = @import("Limits.zig");
const channel = @import("../channel.zig");
const registry = @import("../registry.zig");
const stream_id = @import("../stream_id.zig");

// --------------------------------------------------------- //
// Fields:

allocator: std.mem.Allocator,
/// Which half of the identifier space this endpoint opens on.
role: stream_id.Role,
limits: Limits,
entries: std.ArrayList(channel.Channel),

const Self = @This();

// --------------------------------------------------------- //
// Private:

fn allocError(err: std.mem.Allocator.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.OutOfMemory => Error.ZixWebrtc_DatachannelRegistry_OutOfMemory,
    };
}

/// Map a Channel error onto the same condition of this module.
fn channelInitError(err: channel.Channel.InitError) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_DatachannelChannel_OutOfMemory => {
            return Error.ZixWebrtc_DatachannelRegistry_OutOfMemory;
        },
    };
}

/// Whether a channel may be opened on an identifier by the side that asked.
fn mayOpen(self: Self, stream_identifier: u16, opener: bool, negotiated_streams: u16) bool {
    if (!stream_id.usable(stream_identifier, negotiated_streams)) return false;

    const expected = if (opener) self.role else stream_id.peerRole(self.role);

    return stream_id.ownedBy(expected, stream_identifier);
}

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// The identifier belongs to the other side, or is outside what the association negotiated.
    ZixWebrtc_DatachannelRegistry_BadStreamIdentifier,
    /// A label or protocol longer than this endpoint accepts.
    ZixWebrtc_DatachannelRegistry_FieldTooLong,
    /// The allocator has no memory left.
    ZixWebrtc_DatachannelRegistry_OutOfMemory,
    /// A channel already sits on that identifier.
    ZixWebrtc_DatachannelRegistry_StreamInUse,
    /// The table is at `max_channels`.
    ZixWebrtc_DatachannelRegistry_TooManyChannels,
};

/// Build an empty registry.
///
/// Param:
/// allocator - std.mem.Allocator (must reclaim, channels free their label as they go)
/// role - stream_id.Role (from the DTLS handshake)
/// limits - Limits
///
/// Return:
/// - Registry
pub fn init(allocator: std.mem.Allocator, role: stream_id.Role, limits: Limits) Self {
    return .{
        .allocator = allocator,
        .role = role,
        .limits = limits,
        .entries = .empty,
    };
}

/// Free every channel still held.
///
/// Return:
/// - void
pub fn deinit(self: *Self) void {
    for (self.entries.items) |*item| item.deinit(self.allocator);

    self.entries.deinit(self.allocator);
}

/// How many channels exist.
///
/// Return:
/// - usize
pub fn count(self: Self) usize {
    return self.entries.items.len;
}

/// The channel on a stream identifier.
///
/// Note:
/// - The pointer is valid until the next `add` or `remove`.
///
/// Param:
/// stream_identifier - u16
///
/// Return:
/// - ?*channel.Channel
pub fn find(self: *Self, stream_identifier: u16) ?*channel.Channel {
    for (self.entries.items) |*item| {
        if (item.stream_identifier == stream_identifier) return item;
    }

    return null;
}

/// The channel at a position, for walking the whole set.
///
/// Param:
/// index - usize
///
/// Return:
/// - ?*channel.Channel
pub fn at(self: *Self, index: usize) ?*channel.Channel {
    if (index >= self.entries.items.len) return null;

    return &self.entries.items[index];
}

/// Take a channel into the set.
///
/// Note:
/// - The identifier is checked against the role of whoever opened the channel, which is what
///   stops a peer opening on identifiers this endpoint hands out (RFC 8832 6).
///
/// Param:
/// fields - channel.Fields
/// negotiated_streams - u16 (streams the association settled on)
///
/// Return:
/// - *channel.Channel, valid until the next `add` or `remove`
/// - Error.ZixWebrtc_DatachannelRegistry_TooManyChannels,
///   Error.ZixWebrtc_DatachannelRegistry_StreamInUse,
///   Error.ZixWebrtc_DatachannelRegistry_BadStreamIdentifier,
///   Error.ZixWebrtc_DatachannelRegistry_FieldTooLong
/// - Error.ZixWebrtc_DatachannelRegistry_OutOfMemory
pub fn add(
    self: *Self,
    fields: channel.Fields,
    negotiated_streams: u16,
) Error!*channel.Channel {
    if (self.entries.items.len >= self.limits.max_channels) {
        return Error.ZixWebrtc_DatachannelRegistry_TooManyChannels;
    }
    if (fields.label.len > self.limits.max_label_bytes) {
        return Error.ZixWebrtc_DatachannelRegistry_FieldTooLong;
    }
    if (fields.protocol.len > self.limits.max_protocol_bytes) {
        return Error.ZixWebrtc_DatachannelRegistry_FieldTooLong;
    }
    if (!self.mayOpen(fields.stream_identifier, fields.opener, negotiated_streams)) {
        return Error.ZixWebrtc_DatachannelRegistry_BadStreamIdentifier;
    }
    if (self.find(
        fields.stream_identifier,
    ) != null) return Error.ZixWebrtc_DatachannelRegistry_StreamInUse;

    const opened = channel.Channel.init(
        self.allocator,
        fields,
    ) catch |err| return channelInitError(err);
    errdefer {
        var owned = opened;
        owned.deinit(self.allocator);
    }

    self.entries.append(self.allocator, opened) catch |err| return allocError(err);

    return &self.entries.items[self.entries.items.len - 1];
}

/// Drop a channel and free what it holds.
///
/// Param:
/// stream_identifier - u16
///
/// Return:
/// - bool, whether there was one to drop
pub fn remove(self: *Self, stream_identifier: u16) bool {
    for (self.entries.items, 0..) |*item, index| {
        if (item.stream_identifier != stream_identifier) continue;

        item.deinit(self.allocator);
        _ = self.entries.orderedRemove(index);

        return true;
    }

    return false;
}

/// Drop one channel that has finished closing, if there is one.
///
/// Note:
/// - This is what frees an identifier for reuse, so it is called once the close has been
///   reported to the application and not before.
///
/// Return:
/// - ?u16, the identifier that is now free
pub fn takeClosed(self: *Self) ?u16 {
    for (self.entries.items) |item| {
        if (item.state != .CLOSED) continue;

        const identifier = item.stream_identifier;
        _ = self.remove(identifier);

        return identifier;
    }

    return null;
}

/// The lowest identifier this endpoint may open a new channel on.
///
/// Param:
/// negotiated_streams - u16 (streams the association settled on)
///
/// Return:
/// - ?u16, null when every identifier this endpoint owns is taken
pub fn availableIdentifier(self: *Self, negotiated_streams: u16) ?u16 {
    var candidate: ?u16 = stream_id.first(self.role);

    while (candidate) |identifier| : (candidate = stream_id.next(identifier)) {
        if (!stream_id.usable(identifier, negotiated_streams)) return null;
        if (self.find(identifier) == null) return identifier;
    }

    return null;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const NEGOTIATED: u16 = 128;

test "zix webrtc datachannel: registry init, an empty registry holds nothing" {
    var channels = Self.init(std.testing.allocator, .DTLS_CLIENT, .{});
    defer channels.deinit();

    try std.testing.expectEqual(@as(usize, 0), channels.count());
    try std.testing.expectEqual(@as(?*channel.Channel, null), channels.find(0));
}

test "zix webrtc datachannel: registry add, a channel is found on its identifier" {
    var channels = Self.init(std.testing.allocator, .DTLS_CLIENT, .{});
    defer channels.deinit();

    _ = try channels.add(.{
        .stream_identifier = 0,
        .label = "chat",
        .opener = true,
    }, NEGOTIATED);

    const found = channels.find(0) orelse return error.TestUnexpectedResult;

    try std.testing.expectEqualStrings("chat", found.label);
    try std.testing.expectEqual(@as(usize, 1), channels.count());
}

test "zix webrtc datachannel: registry add, the same identifier twice is refused" {
    var channels = Self.init(std.testing.allocator, .DTLS_CLIENT, .{});
    defer channels.deinit();

    _ = try channels.add(.{
        .stream_identifier = 0,
        .opener = true,
    }, NEGOTIATED);

    try std.testing.expectError(
        error.ZixWebrtc_DatachannelRegistry_StreamInUse,
        channels.add(.{
            .stream_identifier = 0,
            .opener = true,
        }, NEGOTIATED),
    );
}

test "zix webrtc datachannel: registry add, this endpoint cannot open on the peer's half" {
    var channels = Self.init(std.testing.allocator, .DTLS_CLIENT, .{});
    defer channels.deinit();

    try std.testing.expectError(
        error.ZixWebrtc_DatachannelRegistry_BadStreamIdentifier,
        channels.add(.{
            .stream_identifier = 1,
            .opener = true,
        }, NEGOTIATED),
    );
}

test "zix webrtc datachannel: registry add, the peer cannot open on this endpoint's half" {
    var channels = Self.init(std.testing.allocator, .DTLS_CLIENT, .{});
    defer channels.deinit();

    // Accepting this would let the peer take an identifier this endpoint is about to hand out.
    try std.testing.expectError(
        error.ZixWebrtc_DatachannelRegistry_BadStreamIdentifier,
        channels.add(.{
            .stream_identifier = 2,
            .opener = false,
        }, NEGOTIATED),
    );
}

test "zix webrtc datachannel: registry add, an identifier past the streams is refused" {
    var channels = Self.init(std.testing.allocator, .DTLS_CLIENT, .{});
    defer channels.deinit();

    try std.testing.expectError(
        error.ZixWebrtc_DatachannelRegistry_BadStreamIdentifier,
        channels.add(.{
            .stream_identifier = 128,
            .opener = true,
        }, NEGOTIATED),
    );
}

test "zix webrtc datachannel: registry add, the table stops at its ceiling" {
    var channels = Self.init(std.testing.allocator, .DTLS_CLIENT, .{ .max_channels = 2 });
    defer channels.deinit();

    _ = try channels.add(.{
        .stream_identifier = 0,
        .opener = true,
    }, NEGOTIATED);
    _ = try channels.add(.{
        .stream_identifier = 2,
        .opener = true,
    }, NEGOTIATED);

    try std.testing.expectError(
        error.ZixWebrtc_DatachannelRegistry_TooManyChannels,
        channels.add(.{
            .stream_identifier = 4,
            .opener = true,
        }, NEGOTIATED),
    );
}

test "zix webrtc datachannel: registry add, a label past the ceiling is refused" {
    var channels = Self.init(std.testing.allocator, .DTLS_CLIENT, .{ .max_label_bytes = 4 });
    defer channels.deinit();

    try std.testing.expectError(
        error.ZixWebrtc_DatachannelRegistry_FieldTooLong,
        channels.add(.{
            .stream_identifier = 0,
            .label = "far too long",
            .opener = true,
        }, NEGOTIATED),
    );
}

test "zix webrtc datachannel: registry add, a protocol past the ceiling is refused" {
    var channels = Self.init(std.testing.allocator, .DTLS_CLIENT, .{ .max_protocol_bytes = 2 });
    defer channels.deinit();

    try std.testing.expectError(
        error.ZixWebrtc_DatachannelRegistry_FieldTooLong,
        channels.add(.{
            .stream_identifier = 0,
            .protocol = "zix",
            .opener = true,
        }, NEGOTIATED),
    );
}

test "zix webrtc datachannel: registry availableIdentifier, the client walks the even half" {
    var channels = Self.init(std.testing.allocator, .DTLS_CLIENT, .{});
    defer channels.deinit();

    try std.testing.expectEqual(@as(?u16, 0), channels.availableIdentifier(NEGOTIATED));

    _ = try channels.add(.{
        .stream_identifier = 0,
        .opener = true,
    }, NEGOTIATED);

    try std.testing.expectEqual(@as(?u16, 2), channels.availableIdentifier(NEGOTIATED));

    _ = try channels.add(.{
        .stream_identifier = 2,
        .opener = true,
    }, NEGOTIATED);

    try std.testing.expectEqual(@as(?u16, 4), channels.availableIdentifier(NEGOTIATED));
}

test "zix webrtc datachannel: registry availableIdentifier, the server walks the odd half" {
    var channels = Self.init(std.testing.allocator, .DTLS_SERVER, .{});
    defer channels.deinit();

    try std.testing.expectEqual(@as(?u16, 1), channels.availableIdentifier(NEGOTIATED));

    _ = try channels.add(.{
        .stream_identifier = 1,
        .opener = true,
    }, NEGOTIATED);

    try std.testing.expectEqual(@as(?u16, 3), channels.availableIdentifier(NEGOTIATED));
}

test "zix webrtc datachannel: registry availableIdentifier, skips a peer channel" {
    var channels = Self.init(std.testing.allocator, .DTLS_CLIENT, .{});
    defer channels.deinit();

    _ = try channels.add(.{
        .stream_identifier = 1,
        .opener = false,
    }, NEGOTIATED);

    // The peer's channel sits in the odd half, so nothing this endpoint hands out moves.
    try std.testing.expectEqual(@as(?u16, 0), channels.availableIdentifier(NEGOTIATED));
}

test "zix webrtc datachannel: registry availableIdentifier, a narrow association runs out" {
    var channels = Self.init(std.testing.allocator, .DTLS_CLIENT, .{});
    defer channels.deinit();

    _ = try channels.add(.{
        .stream_identifier = 0,
        .opener = true,
    }, 2);

    try std.testing.expectEqual(@as(?u16, null), channels.availableIdentifier(2));
}

test "zix webrtc datachannel: registry remove, the identifier becomes available again" {
    var channels = Self.init(std.testing.allocator, .DTLS_CLIENT, .{});
    defer channels.deinit();

    _ = try channels.add(.{
        .stream_identifier = 0,
        .opener = true,
    }, NEGOTIATED);

    try std.testing.expect(channels.remove(0));
    try std.testing.expectEqual(@as(usize, 0), channels.count());
    try std.testing.expectEqual(@as(?u16, 0), channels.availableIdentifier(NEGOTIATED));
}

test "zix webrtc datachannel: registry remove, an identifier with no channel says so" {
    var channels = Self.init(std.testing.allocator, .DTLS_CLIENT, .{});
    defer channels.deinit();

    try std.testing.expect(!channels.remove(0));
}

test "zix webrtc datachannel: registry takeClosed, only a finished channel is taken" {
    var channels = Self.init(std.testing.allocator, .DTLS_CLIENT, .{});
    defer channels.deinit();

    const opened = try channels.add(.{
        .stream_identifier = 0,
        .opener = true,
    }, NEGOTIATED);
    opened.beginClosing();

    try std.testing.expectEqual(@as(?u16, null), channels.takeClosed());

    opened.noteOutgoingReset();
    opened.noteIncomingReset();

    try std.testing.expectEqual(@as(?u16, 0), channels.takeClosed());
    try std.testing.expectEqual(@as(?u16, null), channels.takeClosed());
    try std.testing.expectEqual(@as(usize, 0), channels.count());
}

test "zix webrtc datachannel: registry at, the whole set can be walked" {
    var channels = Self.init(std.testing.allocator, .DTLS_CLIENT, .{});
    defer channels.deinit();

    _ = try channels.add(.{
        .stream_identifier = 0,
        .opener = true,
    }, NEGOTIATED);
    _ = try channels.add(.{
        .stream_identifier = 2,
        .opener = true,
    }, NEGOTIATED);

    var seen: usize = 0;
    var index: usize = 0;
    while (channels.at(index)) |item| : (index += 1) {
        try std.testing.expectEqual(@as(u16, @intCast(index * 2)), item.stream_identifier);
        seen += 1;
    }

    try std.testing.expectEqual(@as(usize, 2), seen);
}

