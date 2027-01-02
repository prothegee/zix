//! ZIX Webrtc media srtp index Index
//!
//! ### file: src/zix/udp/webrtc/media/srtp_index/Index.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One packet's place in the stream.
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

// --------------------------------------------------------- //
// Fields:

/// The rollover counter this packet belongs under.
roc: u32,
/// The sequence number as it arrived.
sequence: u16,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// The 48-bit index the cipher and the replay list use.
///
/// Return:
/// - u48
pub fn value(self: Self) u48 {
    return (@as(u48, self.roc) << 16) | @as(u48, self.sequence);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc media: srtp index value, the counter is the high 32 bits" {
    try std.testing.expectEqual(@as(u48, 0), (Self{
        .roc = 0,
        .sequence = 0,
    }).value());
    try std.testing.expectEqual(@as(u48, 1), (Self{
        .roc = 0,
        .sequence = 1,
    }).value());
    try std.testing.expectEqual(@as(u48, 65536), (Self{
        .roc = 1,
        .sequence = 0,
    }).value());
    try std.testing.expectEqual(@as(u48, 131071), (Self{
        .roc = 1,
        .sequence = 65535,
    }).value());
}

