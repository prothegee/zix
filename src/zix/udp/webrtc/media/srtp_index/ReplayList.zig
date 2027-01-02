//! ZIX Webrtc media srtp index ReplayList
//!
//! ### file: src/zix/udp/webrtc/media/srtp_index/ReplayList.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The replay list, as a sliding window over accepted indices (RFC 3711 3.3.2).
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
const srtp_index = @import("../srtp_index.zig");

// --------------------------------------------------------- //
// Fields:

/// The highest index accepted so far, the right edge of the window.
highest: u48 = 0,
/// Bit i marks (highest - i) as already accepted.
window: u64 = 0,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Whether an index is worth authenticating.
///
/// Param:
/// index - u48
///
/// Return:
/// - true when it is ahead of the window, or inside it and not yet accepted
/// - false when it duplicates a packet or falls off the left edge
pub fn isNew(self: Self, index: u48) bool {
    if (index > self.highest) return true;

    const behind = self.highest - index;

    if (behind >= srtp_index.REPLAY_WINDOW_BITS) return false;

    return (self.window >> @intCast(behind)) & 1 == 0;
}

/// Record an index as accepted. Call only after the packet authenticates.
///
/// Param:
/// index - u48
///
/// Return:
/// - void
pub fn accept(self: *Self, index: u48) void {
    if (index > self.highest) {
        const advance = index - self.highest;

        self.window =
            if (advance >= srtp_index.REPLAY_WINDOW_BITS) 0 else self.window << @intCast(
                advance,
            );
        self.window |= 1;
        self.highest = index;

        return;
    }

    const behind = self.highest - index;

    if (behind < srtp_index.REPLAY_WINDOW_BITS) self.window |= @as(u64, 1) << @intCast(behind);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc media: srtp index replay, a fresh list accepts index zero exactly once" {
    var list = Self{};

    try std.testing.expect(list.isNew(0));

    list.accept(0);

    try std.testing.expect(!list.isNew(0));
}

test "zix webrtc media: srtp index replay, a repeat is refused and a new one is not" {
    var list = Self{};
    list.accept(100);

    try std.testing.expect(!list.isNew(100));
    try std.testing.expect(list.isNew(101));
    try std.testing.expect(list.isNew(99));

    list.accept(99);
    try std.testing.expect(!list.isNew(99));
}

test "zix webrtc media: srtp index replay, anything past the left edge is refused" {
    var list = Self{};
    list.accept(1000);

    try std.testing.expect(list.isNew(1000 - srtp_index.REPLAY_WINDOW_BITS + 1));
    try std.testing.expect(!list.isNew(1000 - srtp_index.REPLAY_WINDOW_BITS));
    try std.testing.expect(!list.isNew(0));
}

test "zix webrtc media: srtp index replay, the window slides forward" {
    var list = Self{};
    list.accept(10);
    list.accept(11);
    list.accept(50);

    // 10 and 11 are still inside the window at its new position, and 12 never arrived.
    try std.testing.expect(!list.isNew(10));
    try std.testing.expect(!list.isNew(11));
    try std.testing.expect(list.isNew(12));

    // Sliding far enough puts them off the left edge instead, which refuses them for the other
    // reason: too old to tell apart from a replay.
    list.accept(200);
    try std.testing.expect(!list.isNew(12));
}

test "zix webrtc media: srtp index replay, a jump past the window clears it" {
    var list = Self{};
    list.accept(1);
    list.accept(1000);

    try std.testing.expect(!list.isNew(1000));
    try std.testing.expect(!list.isNew(1));

    // 1 is now off the left edge rather than remembered, which is the same answer for a
    // different reason, and 999 is inside the window and unseen.
    try std.testing.expect(list.isNew(999));
}

test "zix webrtc media: srtp index replay, an unauthenticated packet leaves no mark" {
    // isNew is a question, not a decision. Asking it repeatedly must not consume anything.
    var list = Self{};
    list.accept(50);

    try std.testing.expect(list.isNew(51));
    try std.testing.expect(list.isNew(51));
    try std.testing.expect(list.isNew(51));

    list.accept(51);
    try std.testing.expect(!list.isNew(51));
}

