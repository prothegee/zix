//! ZIX Http3 h3 qpack decoder instruction
//!
//! ### file: src/zix/udp/http3/h3/qpack/decoder_instruction.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One QPACK decoder stream instruction (RFC 9204 4.4).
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
// Public:

/// The instruction and its payload, a stream ID or an increment.
pub const DecoderInstruction = union(enum) {
    /// Section Acknowledgment (4.4.1): the acknowledged stream ID.
    section_ack: u64,
    /// Stream Cancellation (4.4.2): the cancelled stream ID.
    stream_cancel: u64,
    /// Insert Count Increment (4.4.3): how far the Known Received Count moves.
    insert_count_increment: u64,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 h3 qpack: decoder instruction, keeps the payload" {
    const instruction: DecoderInstruction = .{
        .stream_cancel = 8,
    };

    try std.testing.expectEqual(@as(u64, 8), instruction.stream_cancel);
}

test "zix http3 h3 qpack: decoder instruction, has the three kinds" {
    try std.testing.expectEqual(
        @as(usize, 3),
        @typeInfo(DecoderInstruction).@"union".field_names.len,
    );
}

