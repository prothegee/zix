//! ZIX Http3 h3 StreamFrame
//!
//! ### file: src/zix/udp/http3/h3/StreamFrame.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One HTTP/3 frame of a request stream as offsets, so a caller holding the bytes
//! as mutable can move payloads while it reads.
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

/// The HTTP/3 frame type (RFC 9114 7.2): 0x00 DATA, 0x01 HEADERS.
kind: u64,
/// Where the payload starts in the stream bytes.
start: usize,
/// Payload bytes present. For a cut frame, what arrived.
len: usize,
/// True when the frame ran past the bytes that arrived.
cut: bool = false,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 h3: StreamFrame, defaults to an uncut frame" {
    const frame: Self = .{
        .kind = 0x00,
        .start = 2,
        .len = 4,
    };

    try std.testing.expect(!frame.cut);
    try std.testing.expectEqual(@as(usize, 4), frame.len);
}

