//! ZIX fix Answer
//!
//! ### file: src/zix/tcp/fix/Answer.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One reply the engine owes the peer: the built bytes, whether the session
//! ends after it, and the label of its session log line.
//!
//! ### note:
//!
//! bytes borrows the caller output buffer of admin.answer or admin.idle.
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

/// The complete reply message.
bytes: []const u8,
/// Close the connection once bytes are written.
close: bool = false,
/// State word of the session log line, e.g. "Logon".
label: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix fix: Answer, close defaults to false" {
    const answer: Self = .{
        .bytes = "8=FIX.4.2\x01",
        .label = "Heartbeat",
    };

    try std.testing.expect(!answer.close);
    try std.testing.expectEqualStrings("Heartbeat", answer.label);
}

test "zix fix: Answer, keeps a closing reply" {
    const answer: Self = .{
        .bytes = "",
        .close = true,
        .label = "Logout",
    };

    try std.testing.expect(answer.close);
    try std.testing.expectEqual(@as(usize, 0), answer.bytes.len);
}

