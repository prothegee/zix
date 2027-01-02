//! ZIX Webrtc datachannel dcep channel type
//!
//! ### file: src/zix/udp/webrtc/datachannel/dcep/channel_type.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! How a channel behaves, as one byte (RFC 8832 8.2.2).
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
const dcep = @import("../dcep.zig");

// --------------------------------------------------------- //
// Public:

/// How a channel behaves, as one byte (RFC 8832 8.2.2).
pub const ChannelType = enum(u8) {
    RELIABLE = 0x00,
    /// Retransmit a message at most `reliability_parameter` times.
    PARTIAL_RELIABLE_REXMIT = 0x01,
    /// Give up on a message `reliability_parameter` milliseconds after it was handed over.
    PARTIAL_RELIABLE_TIMED = 0x02,
    RELIABLE_UNORDERED = 0x80,
    PARTIAL_RELIABLE_REXMIT_UNORDERED = 0x81,
    PARTIAL_RELIABLE_TIMED_UNORDERED = 0x82,
    _,

    /// Whether messages may be delivered without waiting for earlier ones.
    ///
    /// Return:
    /// - bool
    pub fn isUnordered(self: ChannelType) bool {
        return @backingInt(self) & dcep.UNORDERED_FLAG != 0;
    }

    /// Whether every message is delivered however long it takes.
    ///
    /// Return:
    /// - bool
    pub fn isReliable(self: ChannelType) bool {
        return @backingInt(self) & ~dcep.UNORDERED_FLAG == @backingInt(ChannelType.RELIABLE);
    }

    /// Whether the reliability parameter counts retransmissions.
    ///
    /// Return:
    /// - bool
    pub fn limitsRetransmissions(self: ChannelType) bool {
        return @backingInt(
            self,
        ) & ~dcep.UNORDERED_FLAG == @backingInt(ChannelType.PARTIAL_RELIABLE_REXMIT);
    }

    /// Whether the reliability parameter is a lifetime in milliseconds.
    ///
    /// Return:
    /// - bool
    pub fn limitsLifetime(self: ChannelType) bool {
        return @backingInt(
            self,
        ) & ~dcep.UNORDERED_FLAG == @backingInt(ChannelType.PARTIAL_RELIABLE_TIMED);
    }
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

/// A DATA_CHANNEL_OPEN for an unordered channel that retransmits twice, label "chat", no
/// protocol. Built by hand from RFC 8832 5.1 rather than by this file's own writer.
const sample_open: [16]u8 = .{
    0x03, 0x81, 0x01, 0x00,
    0x00, 0x00, 0x00, 0x02,
    0x00, 0x04, 0x00, 0x00,
    'c',  'h',  'a',  't',
};

test "zix webrtc datachannel: dcep readOpen, the hand-built sample reads field for field" {
    const open = try dcep.readOpen(&sample_open);

    try std.testing.expectEqual(
        ChannelType.PARTIAL_RELIABLE_REXMIT_UNORDERED,
        open.channel_type,
    );
    try std.testing.expectEqual(@as(u16, 256), open.priority);
    try std.testing.expectEqual(@as(u32, 2), open.reliability_parameter);
    try std.testing.expectEqualStrings("chat", open.label);
    try std.testing.expectEqualStrings("", open.protocol);
}

test "zix webrtc datachannel: dcep channel type, the unordered bit ignores the reliability" {
    try std.testing.expect(!ChannelType.RELIABLE.isUnordered());
    try std.testing.expect(ChannelType.RELIABLE_UNORDERED.isUnordered());
    try std.testing.expect(ChannelType.RELIABLE.isReliable());
    try std.testing.expect(ChannelType.RELIABLE_UNORDERED.isReliable());
}

test "zix webrtc datachannel: dcep channel type, each pair names what its parameter counts" {
    try std.testing.expect(ChannelType.PARTIAL_RELIABLE_REXMIT.limitsRetransmissions());
    try std.testing.expect(
        ChannelType.PARTIAL_RELIABLE_REXMIT_UNORDERED.limitsRetransmissions(),
    );
    try std.testing.expect(ChannelType.PARTIAL_RELIABLE_TIMED.limitsLifetime());
    try std.testing.expect(ChannelType.PARTIAL_RELIABLE_TIMED_UNORDERED.limitsLifetime());
    try std.testing.expect(!ChannelType.RELIABLE.limitsRetransmissions());
    try std.testing.expect(!ChannelType.RELIABLE.limitsLifetime());
}

