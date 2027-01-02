//! ZIX Webrtc sdp rtcp feedback Feedback
//!
//! ### file: src/zix/udp/webrtc/sdp/rtcp_feedback/Feedback.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One feedback entry.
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
const rtcp_feedback = @import("../rtcp_feedback.zig");

// --------------------------------------------------------- //
// Fields:

applies: rtcp_feedback.Applies,
/// "nack", "ack", "ccm", "trr-int", or a registered name.
kind: []const u8,
/// "pli", "fir", "rpsi", and so on. Absent for the plain form.
parameter: ?[]const u8,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Whether this entry covers a payload type.
///
/// Param:
/// payload_type - u7
///
/// Return:
/// - bool
pub fn covers(self: Self, payload_type: u7) bool {
    return switch (self.applies) {
        .ALL => true,
        .ONE => |only| only == payload_type,
    };
}

/// Whether zix implements the message this entry names.
///
/// Note:
/// - The list is short on purpose and matches udp/webrtc/media/feedback.zig exactly. Adding a
///   name here without the code behind it puts a promise in the answer that is not kept.
///
/// Return:
/// - bool
pub fn isSupported(self: Self) bool {
    if (!std.mem.eql(u8, self.kind, "nack")) return false;

    const parameter = self.parameter orelse return true;

    return std.mem.eql(u8, parameter, "pli");
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testFeedback(kind: []const u8, parameter: ?[]const u8) Self {
    return .{
        .applies = .{ .ONE = 96 },
        .kind = kind,
        .parameter = parameter,
    };
}

test "zix webrtc sdp: Feedback, nack and nack pli are supported" {
    try std.testing.expect(testFeedback("nack", null).isSupported());
    try std.testing.expect(testFeedback("nack", "pli").isSupported());
}

test "zix webrtc sdp: Feedback, other messages are not supported" {
    try std.testing.expect(!testFeedback("nack", "rpsi").isSupported());
    try std.testing.expect(!testFeedback("ccm", "fir").isSupported());
    try std.testing.expect(!testFeedback("transport-cc", null).isSupported());
}

test "zix webrtc sdp: Feedback, a wildcard covers every payload type" {
    var wildcard = testFeedback("nack", null);
    wildcard.applies = .ALL;

    try std.testing.expect(wildcard.covers(0) and wildcard.covers(127));
    try std.testing.expect(testFeedback("nack", null).covers(96));
    try std.testing.expect(!testFeedback("nack", null).covers(97));
}

