//! ZIX Http3 quic ParsedFrame
//!
//! ### file: src/zix/udp/http3/quic/ParsedFrame.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One parsed QUIC frame plus how many payload bytes it consumed.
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
const Frame = @import("frame_kind.zig").Frame;

// --------------------------------------------------------- //
// Fields:

/// The decoded frame, views into the payload.
frame: Frame,
/// Bytes the frame took from the front of the payload.
len: usize,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: ParsedFrame, keeps the frame and its length" {
    const parsed: Self = .{
        .frame = .{
            .padding = 3,
        },
        .len = 3,
    };

    try std.testing.expectEqual(@as(usize, 3), parsed.frame.padding);
    try std.testing.expectEqual(@as(usize, 3), parsed.len);
}

