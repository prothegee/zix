//! ZIX Webrtc datachannel dcep priority
//!
//! ### file: src/zix/udp/webrtc/datachannel/dcep/priority.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The four priorities RFC 8831 6.4 says to use.
//!
//! ### note:
//!
//! - The field is two bytes wide and any value fits, so this is a set of names rather than a
//!   closed list. Nothing in zix schedules on it yet.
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
// Public:

/// The four priorities RFC 8831 6.4 says to use.
///
/// Note:
/// - The field is two bytes wide and any value fits, so this is a set of names rather than a
///   closed list. Nothing in zix schedules on it yet.
pub const Priority = enum(u16) {
    BELOW_NORMAL = 128,
    NORMAL = 256,
    HIGH = 512,
    EXTRA_HIGH = 1024,
    _,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc datachannel: dcep priority, the four named values match RFC 8831 6.4" {
    try std.testing.expectEqual(@as(u16, 128), @backingInt(Priority.BELOW_NORMAL));
    try std.testing.expectEqual(@as(u16, 256), @backingInt(Priority.NORMAL));
    try std.testing.expectEqual(@as(u16, 512), @backingInt(Priority.HIGH));
    try std.testing.expectEqual(@as(u16, 1024), @backingInt(Priority.EXTRA_HIGH));
}

