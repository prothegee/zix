//! ZIX fix RingResult
//!
//! ### file: src/zix/tcp/fix/RingResult.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Outcome of one ring pass over the received bytes of a connection: what was
//! consumed, whether to close, and how many messages were served.
//!
//! ### note:
//!
//! consumed counts whole messages only. The caller keeps the bytes after it as
//! the start of the next message.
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

/// Bytes taken from the front of the received buffer.
consumed: usize = 0,
/// Close the connection once the staged replies are sent.
close: bool = false,
/// Whole messages handled in the pass.
served: usize = 0,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix fix: RingResult, defaults to nothing consumed and open" {
    const result: Self = .{};

    try std.testing.expectEqual(@as(usize, 0), result.consumed);
    try std.testing.expect(!result.close);
    try std.testing.expectEqual(@as(usize, 0), result.served);
}

test "zix fix: RingResult, keeps a closing pass" {
    const result: Self = .{
        .consumed = 40,
        .close = true,
        .served = 2,
    };

    try std.testing.expectEqual(@as(usize, 40), result.consumed);
    try std.testing.expect(result.close);
    try std.testing.expectEqual(@as(usize, 2), result.served);
}

