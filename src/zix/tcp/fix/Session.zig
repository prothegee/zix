//! ZIX fix Session
//!
//! ### file: src/zix/tcp/fix/Session.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! State of one FIX session: outbound MsgSeqNum, the peer CompID from its
//! Logon, and the heartbeat flags. Shared by serveConn and the ring.
//!
//! ### note:
//!
//! The session counts as logged on once a Logon carried a non-empty
//! SenderCompID. A CompID past MAX_COMP_ID is refused, never cut short.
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
// Fields:

/// MsgSeqNum (tag 34) of the next outbound message.
seq_out: u32 = 1,
/// Peer SenderCompID bytes, valid up to peer_len.
peer_comp_id: [MAX_COMP_ID]u8 = undefined,
/// Bytes of peer_comp_id in use. 0 before Logon.
peer_len: usize = 0,
/// Set once an idle TestRequest went out and a reply is awaited.
sent_test_request: bool = false,
/// Monotonic milliseconds of the last received bytes (ring heartbeat timer).
last_activity_ms: u64 = 0,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Longest peer CompID a session keeps.
pub const MAX_COMP_ID: usize = 64;

/// The peer CompID, empty before Logon.
///
/// Return:
/// - []const u8 (borrowed from the session)
pub fn peer(self: *const Self) []const u8 {
    return self.peer_comp_id[0..self.peer_len];
}

/// Whether a Logon named the peer.
///
/// Return:
/// - bool
pub fn loggedOn(self: *const Self) bool {
    return self.peer_len > 0;
}

/// Store the peer CompID from a Logon.
///
/// Param:
/// sender - []const u8 (SenderCompID of the Logon, may be empty)
///
/// Return:
/// - true when stored
/// - false when sender is longer than MAX_COMP_ID, the session is unchanged
pub fn remember(self: *Self, sender: []const u8) bool {
    if (sender.len > MAX_COMP_ID) return false;

    @memcpy(self.peer_comp_id[0..sender.len], sender);
    self.peer_len = sender.len;

    return true;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix fix: Session, starts at sequence 1 and logged off" {
    const session: Self = .{};

    try std.testing.expectEqual(@as(u32, 1), session.seq_out);
    try std.testing.expect(!session.loggedOn());
    try std.testing.expectEqual(@as(usize, 0), session.peer().len);
    try std.testing.expect(!session.sent_test_request);
    try std.testing.expectEqual(@as(u64, 0), session.last_activity_ms);
}

test "zix fix: Session, remember stores the peer CompID" {
    var session: Self = .{};

    try std.testing.expect(session.remember("CLIENT"));

    try std.testing.expectEqualStrings("CLIENT", session.peer());
    try std.testing.expect(session.loggedOn());
}

test "zix fix: Session, remember an empty CompID stays logged off" {
    var session: Self = .{};

    try std.testing.expect(session.remember(""));

    try std.testing.expect(!session.loggedOn());
}

test "zix fix: Session, remember replaces an earlier CompID" {
    var session: Self = .{};
    _ = session.remember("FIRST_CLIENT");

    try std.testing.expect(session.remember("B"));

    try std.testing.expectEqualStrings("B", session.peer());
}

test "zix fix: Session, remember at MAX_COMP_ID is kept" {
    var session: Self = .{};
    const exact: [MAX_COMP_ID]u8 = @splat('c');

    try std.testing.expect(session.remember(&exact));

    try std.testing.expectEqual(MAX_COMP_ID, session.peer().len);
}

test "zix fix: Session, remember past MAX_COMP_ID is refused" {
    var session: Self = .{};
    _ = session.remember("CLIENT");
    const long: [MAX_COMP_ID + 1]u8 = @splat('c');

    try std.testing.expect(!session.remember(&long));

    try std.testing.expectEqualStrings("CLIENT", session.peer());
}

