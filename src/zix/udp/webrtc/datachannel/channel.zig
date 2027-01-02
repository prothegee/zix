//! ZIX Webrtc datachannel channel
//!
//! ### file: src/zix/udp/webrtc/datachannel/channel.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! WebRTC data channel, one channel (RFC 8831 6.4, RFC 8832 6).
//!
//! ### note:
//!
//! - A channel is a pair of streams sharing one identifier, one each way, and both sides use the
//!   same properties (RFC 8832 4). So one set of options describes both directions.
//! - Until something has been heard back on a channel, everything goes out ordered even when the
//!   channel is unordered (RFC 8832 6). Otherwise a message can overtake the DATA_CHANNEL_OPEN
//!   that explains what the channel is, and arrive on a stream the peer knows nothing about.
//! - A lifetime in DCEP is a duration from when the message was handed over, while the send
//!   queue wants a deadline on the caller's clock. The conversion needs the clock, which is why
//!   `reliability` takes one rather than being a field.
//! - Closing takes both directions. This endpoint resets its outgoing stream and the peer resets
//!   its own, and only when both have happened is the identifier free again (RFC 8831 6.7). The
//!   two flags exist because either side can start it.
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
const dcep = @import("dcep.zig");

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// A retransmission limit and a lifetime were both asked for. DCEP has no channel type for
    /// that pair (RFC 8832 5.1).
    ZixWebrtc_DatachannelChannelType_ConflictingReliability,
    /// A channel type outside the six RFC 8832 5.1 defines.
    ZixWebrtc_DatachannelChannelType_UnknownChannelType,
};

/// How a channel sends, in the terms an application uses.
pub const Options = @import("channel/Options.zig");

/// What a channel is built from.
pub const Fields = @import("channel/Fields.zig");

/// One data channel.
pub const Channel = @import("channel/Channel.zig");

/// Where a channel is in its life.
pub const State = @import("channel/state.zig").State;

/// The DCEP channel type that describes a set of options.
///
/// Param:
/// options - Options
///
/// Return:
/// - dcep.ChannelType
/// - Error.ZixWebrtc_DatachannelChannelType_ConflictingReliability if a retransmission limit and
///   a lifetime were both given
pub fn channelTypeFor(options: Options) Error!dcep.ChannelType {
    if (options.max_retransmits != null and options.max_lifetime_ms != null) {
        return Error.ZixWebrtc_DatachannelChannelType_ConflictingReliability;
    }

    const unordered: u8 = if (options.ordered) 0 else dcep.UNORDERED_FLAG;

    if (options.max_retransmits != null) {
        return @fromBackingInt(
            @intCast(@backingInt(dcep.ChannelType.PARTIAL_RELIABLE_REXMIT) | unordered),
        );
    }

    if (options.max_lifetime_ms != null) {
        return @fromBackingInt(
            @intCast(@backingInt(dcep.ChannelType.PARTIAL_RELIABLE_TIMED) | unordered),
        );
    }

    return @fromBackingInt(@intCast(@backingInt(dcep.ChannelType.RELIABLE) | unordered));
}

/// The reliability parameter that goes out with a set of options.
///
/// Note:
/// - Zero on a reliable channel, which is what RFC 8832 5.1 requires a sender to put there.
///
/// Param:
/// options - Options
///
/// Return:
/// - u32
pub fn reliabilityParameterFor(options: Options) u32 {
    if (options.max_retransmits) |limit| return limit;
    if (options.max_lifetime_ms) |lifetime| return lifetime;

    return 0;
}

/// The options a DATA_CHANNEL_OPEN describes.
///
/// Note:
/// - The parameter is read only when the channel type says it means something. On a reliable
///   channel a sender may put anything there and a receiver has to ignore it
///   (RFC 8832 5.1 Table 1).
///
/// Param:
/// channel_type - dcep.ChannelType
/// reliability_parameter - u32
///
/// Return:
/// - Options
/// - Error.ZixWebrtc_DatachannelChannelType_UnknownChannelType
pub fn optionsFor(channel_type: dcep.ChannelType, reliability_parameter: u32) Error!Options {
    if (!dcep.isKnownChannelType(
        channel_type,
    )) return Error.ZixWebrtc_DatachannelChannelType_UnknownChannelType;

    const ordered = !channel_type.isUnordered();

    if (channel_type.limitsRetransmissions()) {
        // The field is four bytes wide and a retransmission count is two, so a peer asking for
        // more retries than that is asking for every retry there is.
        const limit = @min(reliability_parameter, std.math.maxInt(u16));

        return .{
            .ordered = ordered,
            .max_retransmits = @intCast(limit),
        };
    }

    if (channel_type.limitsLifetime()) {
        return .{
            .ordered = ordered,
            .max_lifetime_ms = reliability_parameter,
        };
    }

    return .{ .ordered = ordered };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc datachannel: channel channelTypeFor, the four ordered and unordered pairs" {
    try std.testing.expectEqual(dcep.ChannelType.RELIABLE, try channelTypeFor(.{}));
    try std.testing.expectEqual(
        dcep.ChannelType.RELIABLE_UNORDERED,
        try channelTypeFor(.{ .ordered = false }),
    );
    try std.testing.expectEqual(
        dcep.ChannelType.PARTIAL_RELIABLE_REXMIT,
        try channelTypeFor(.{ .max_retransmits = 2 }),
    );
    try std.testing.expectEqual(
        dcep.ChannelType.PARTIAL_RELIABLE_TIMED_UNORDERED,
        try channelTypeFor(.{
            .ordered = false,
            .max_lifetime_ms = 500,
        }),
    );
}

test "zix webrtc datachannel: channel channelTypeFor, limit plus lifetime is refused" {
    try std.testing.expectError(
        error.ZixWebrtc_DatachannelChannelType_ConflictingReliability,
        channelTypeFor(.{
            .max_retransmits = 2,
            .max_lifetime_ms = 500,
        }),
    );
}

test "zix webrtc datachannel: channel reliabilityParameterFor, a reliable channel sends zero" {
    try std.testing.expectEqual(@as(u32, 0), reliabilityParameterFor(.{}));
    try std.testing.expectEqual(@as(u32, 2), reliabilityParameterFor(.{ .max_retransmits = 2 }));
    try std.testing.expectEqual(
        @as(u32, 500),
        reliabilityParameterFor(.{ .max_lifetime_ms = 500 }),
    );
}

test "zix webrtc datachannel: channel optionsFor, a reliable type ignores the parameter" {
    const options = try optionsFor(.RELIABLE, 9_999);

    try std.testing.expect(options.ordered);
    try std.testing.expectEqual(@as(?u16, null), options.max_retransmits);
    try std.testing.expectEqual(@as(?u32, null), options.max_lifetime_ms);
}

test "zix webrtc datachannel: channel optionsFor, each partial type reads its parameter" {
    const retries = try optionsFor(.PARTIAL_RELIABLE_REXMIT, 4);
    const lifetime = try optionsFor(.PARTIAL_RELIABLE_TIMED_UNORDERED, 750);

    try std.testing.expectEqual(@as(?u16, 4), retries.max_retransmits);
    try std.testing.expectEqual(@as(?u32, null), retries.max_lifetime_ms);
    try std.testing.expectEqual(@as(?u32, 750), lifetime.max_lifetime_ms);
    try std.testing.expect(!lifetime.ordered);
}

test "zix webrtc datachannel: channel optionsFor, too many retransmissions are clamped" {
    const options = try optionsFor(.PARTIAL_RELIABLE_REXMIT, 100_000);

    try std.testing.expectEqual(@as(?u16, std.math.maxInt(u16)), options.max_retransmits);
}

test "zix webrtc datachannel: channel optionsFor, an undefined channel type is refused" {
    try std.testing.expectError(
        error.ZixWebrtc_DatachannelChannelType_UnknownChannelType,
        optionsFor(@fromBackingInt(@intCast(0x7F)), 0),
    );
}

