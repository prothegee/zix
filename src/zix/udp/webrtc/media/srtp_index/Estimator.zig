//! ZIX Webrtc media srtp index Estimator
//!
//! ### file: src/zix/udp/webrtc/media/srtp_index/Estimator.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The receiver-side rollover counter and highest sequence number (RFC 3711 3.3.1).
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
const Index = @import("Index.zig");
const ReplayList = @import("ReplayList.zig");
const srtp_index = @import("../srtp_index.zig");

// --------------------------------------------------------- //
// Fields:

/// The counter as it stands, which only `accept` moves.
roc: u32 = 0,
/// s_l in the RFC, the highest sequence number accepted under the current counter.
highest_sequence: u16 = 0,
/// Whether any packet has been accepted yet, which decides how the first one is read.
started: bool = false,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Work out which rollover counter a sequence number belongs under.
///
/// Note:
/// - Pure. Nothing is remembered until `accept` is called with the result.
/// - The first packet of a stream sets the starting point rather than being compared against
///   one, so it always lands on the counter as it stands.
///
/// Param:
/// sequence - u16 (as it arrived in the packet)
///
/// Return:
/// - Index
pub fn estimate(self: Self, sequence: u16) Index {
    if (!self.started) return .{
        .roc = self.roc,
        .sequence = sequence,
    };

    const highest: i64 = self.highest_sequence;
    const arrived: i64 = sequence;

    if (highest < srtp_index.SEQUENCE_MIDPOINT) {
        // Near the bottom of the range, so a much larger number is a straggler from before
        // the last wrap.
        if (arrived - highest > srtp_index.SEQUENCE_MIDPOINT) return .{
            .roc = self.roc -% 1,
            .sequence = sequence,
        };

        return .{
            .roc = self.roc,
            .sequence = sequence,
        };
    }

    // Near the top, so a much smaller number has wrapped into the next counter.
    if (highest - srtp_index.SEQUENCE_MIDPOINT > arrived) return .{
        .roc = self.roc +% 1,
        .sequence = sequence,
    };

    return .{
        .roc = self.roc,
        .sequence = sequence,
    };
}

/// Record an index as accepted. Call only after the packet authenticates.
///
/// Param:
/// index - Index (exactly what `estimate` returned for this packet)
///
/// Return:
/// - void
pub fn accept(self: *Self, index: Index) void {
    if (!self.started) {
        self.started = true;
        self.roc = index.roc;
        self.highest_sequence = index.sequence;

        return;
    }

    // A straggler from before the last wrap moves nothing.
    if (index.roc == self.roc -% 1) return;

    if (index.roc == self.roc) {
        if (index.sequence > self.highest_sequence) self.highest_sequence = index.sequence;

        return;
    }

    self.roc = index.roc;
    self.highest_sequence = index.sequence;
}

/// Whether an estimate sits before the very first packet of the stream.
///
/// Note:
/// - A counter of 0 has no counter before it, so such an estimate wraps around to the largest
///   one. Accepting it would put every later packet in the past.
///
/// Param:
/// index - Index (what `estimate` returned)
///
/// Return:
/// - bool
pub fn isBeforeStart(self: Self, index: Index) bool {
    return self.roc == 0 and index.roc == std.math.maxInt(u32);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc media: srtp index estimate, the first packet sets the starting point" {
    var estimator = Self{};

    // A stream can start anywhere, RTP picks its first sequence number at random.
    const first = estimator.estimate(40000);

    try std.testing.expectEqual(@as(u32, 0), first.roc);
    try std.testing.expectEqual(@as(u16, 40000), first.sequence);

    estimator.accept(first);

    try std.testing.expectEqual(@as(u16, 40000), estimator.highest_sequence);
    try std.testing.expectEqual(@as(u32, 0), estimator.roc);
}

test "zix webrtc media: srtp index estimate, packets in order keep the same counter" {
    var estimator = Self{};

    for (100..110) |sequence| {
        const index = estimator.estimate(@intCast(sequence));

        try std.testing.expectEqual(@as(u32, 0), index.roc);
        estimator.accept(index);
    }

    try std.testing.expectEqual(@as(u16, 109), estimator.highest_sequence);
}

test "zix webrtc media: srtp index estimate, the counter steps when the sequence wraps" {
    var estimator = Self{};
    estimator.accept(estimator.estimate(65534));
    estimator.accept(estimator.estimate(65535));

    const wrapped = estimator.estimate(0);

    try std.testing.expectEqual(@as(u32, 1), wrapped.roc);
    try std.testing.expectEqual(@as(u48, 65536), wrapped.value());

    estimator.accept(wrapped);

    try std.testing.expectEqual(@as(u32, 1), estimator.roc);
    try std.testing.expectEqual(@as(u16, 0), estimator.highest_sequence);
}

test "zix webrtc media: srtp index estimate, a packet from before the wrap keeps the counter" {
    var estimator = Self{};
    estimator.accept(estimator.estimate(65535));
    estimator.accept(estimator.estimate(1));

    try std.testing.expectEqual(@as(u32, 1), estimator.roc);

    // 65534 was sent before the wrap, so it belongs under the counter as it was.
    const straggler = estimator.estimate(65534);

    try std.testing.expectEqual(@as(u32, 0), straggler.roc);
    try std.testing.expectEqual(@as(u48, 65534), straggler.value());
}

test "zix webrtc media: srtp index accept, a straggler moves nothing" {
    var estimator = Self{};
    estimator.accept(estimator.estimate(65535));
    estimator.accept(estimator.estimate(1));

    estimator.accept(estimator.estimate(65534));

    try std.testing.expectEqual(@as(u32, 1), estimator.roc);
    try std.testing.expectEqual(@as(u16, 1), estimator.highest_sequence);
}

test "zix webrtc media: srtp index accept, a late packet does not lower it" {
    var estimator = Self{};
    estimator.accept(estimator.estimate(100));
    estimator.accept(estimator.estimate(105));
    estimator.accept(estimator.estimate(102));

    try std.testing.expectEqual(@as(u16, 105), estimator.highest_sequence);
    try std.testing.expectEqual(@as(u32, 0), estimator.roc);
}

test "zix webrtc media: srtp index estimate, it is pure until accept is called" {
    // This is what keeps a forged packet from dragging the counter forward. Guessing costs
    // nothing until the tag has been checked.
    var estimator = Self{};
    estimator.accept(estimator.estimate(10));

    _ = estimator.estimate(60000);
    _ = estimator.estimate(0);
    _ = estimator.estimate(65535);

    try std.testing.expectEqual(@as(u32, 0), estimator.roc);
    try std.testing.expectEqual(@as(u16, 10), estimator.highest_sequence);
}

test "zix webrtc media: srtp index estimate, the midpoint decides which way a jump is read" {
    var estimator = Self{};
    estimator.accept(estimator.estimate(100));

    // Just inside half a range ahead is read as a forward jump, still under this counter.
    try std.testing.expectEqual(@as(u32, 0), estimator.estimate(100 + 32768).roc);

    // Just past it is read as a straggler from the previous counter instead.
    try std.testing.expectEqual(@as(u32, 0) -% 1, estimator.estimate(100 + 32769).roc);
}

test "zix webrtc media: srtp index estimate, near the top of the range a small number wrapped" {
    var estimator = Self{};
    estimator.accept(estimator.estimate(40000));

    // 40000 - 32768 is 7232, so anything below that has wrapped.
    try std.testing.expectEqual(@as(u32, 1), estimator.estimate(7231).roc);
    try std.testing.expectEqual(@as(u32, 0), estimator.estimate(7232).roc);
}

test "zix webrtc media: srtp index, the counter wraps at its own ceiling without panicking" {
    var estimator = Self{
        .roc = 0xFFFFFFFF,
        .highest_sequence = 65535,
        .started = true,
    };
    const wrapped = estimator.estimate(0);

    try std.testing.expectEqual(@as(u32, 0), wrapped.roc);

    estimator.accept(wrapped);
    try std.testing.expectEqual(@as(u32, 0), estimator.roc);
}

test "zix webrtc media: srtp index isBeforeStart, a straggler at counter 0 has no counter" {
    var estimator = Self{};
    estimator.accept(estimator.estimate(5));

    try std.testing.expect(estimator.isBeforeStart(estimator.estimate(65534)));
    try std.testing.expect(!estimator.isBeforeStart(estimator.estimate(4)));
}

test "zix webrtc media: srtp index isBeforeStart, a straggler after a wrap is fine" {
    var estimator = Self{};
    estimator.accept(estimator.estimate(65535));
    estimator.accept(estimator.estimate(1));

    try std.testing.expect(!estimator.isBeforeStart(estimator.estimate(65534)));
}

test "zix webrtc media: srtp index, the estimator and the list work on the same number" {
    var estimator = Self{};
    var list = ReplayList{};

    const first = estimator.estimate(65535);
    try std.testing.expect(list.isNew(first.value()));

    estimator.accept(first);
    list.accept(first.value());

    const wrapped = estimator.estimate(0);
    try std.testing.expectEqual(@as(u48, 65536), wrapped.value());
    try std.testing.expect(list.isNew(wrapped.value()));

    estimator.accept(wrapped);
    list.accept(wrapped.value());

    // Replaying the packet from before the wrap is refused on its index, not on its sequence
    // number, which is the whole reason the index is 48 bits wide.
    try std.testing.expect(!list.isNew(estimator.estimate(65535).value()));
}

