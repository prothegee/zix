//! ZIX Webrtc sctp sack
//!
//! ### file: src/zix/udp/webrtc/sctp/sack.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! SCTP selective acknowledgement, the SACK chunk (RFC 9260 3.3.4).
//!
//! ### note:
//!
//! - Gap blocks are OFFSETS from the cumulative TSN, not TSNs. Reading them as absolute numbers
//!   works for a while and then fails once the counter wraps or the association has run long
//!   enough for the offsets to be small and the TSNs large. `GapAckBlock.firstTsn` does the
//!   addition in one place.
//! - Blocks are isolated: the TSN just before a block and the TSN just after it are both
//!   missing. Two adjacent runs are one block, never two.
//! - The duplicate list counts arrivals, not TSNs. The same TSN received three times is listed
//!   twice, and the list resets after every SACK.
//! - The gap block list is what tells the sender to fast retransmit, so a receiver that never
//!   reports blocks turns every loss into a timeout.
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

pub const Error = error{
    /// The output buffer is too small.
    ZixWebrtc_SctpSack_NoSpace,
    /// More blocks or duplicates than the 16-bit counts can hold.
    ZixWebrtc_SctpSack_TooManyEntries,
    /// Fewer bytes than the fixed fields and the lists the counts announce.
    ZixWebrtc_SctpSack_Truncated,
};

/// Cumulative TSN ack, a_rwnd, block count, duplicate count.
pub const FIXED_LEN: usize = 12;

/// One gap ack block on the wire: a start offset and an end offset.
pub const GAP_BLOCK_LEN: usize = 4;

/// One duplicate TSN on the wire.
pub const DUPLICATE_LEN: usize = 4;

/// One run of TSNs that arrived after a hole.
pub const GapAckBlock = @import("sack/GapAckBlock.zig");

/// A parsed SACK, borrowing the chunk value it was read from.
pub const Sack = @import("sack/Sack.zig");

/// What goes into a SACK being built.
pub const Fields = @import("sack/Fields.zig");

/// Size of the chunk value for given list lengths.
///
/// Param:
/// gap_block_count - usize
/// duplicate_count - usize
///
/// Return:
/// - usize
pub fn valueLen(gap_block_count: usize, duplicate_count: usize) usize {
    return FIXED_LEN + gap_block_count * GAP_BLOCK_LEN + duplicate_count * DUPLICATE_LEN;
}

/// Read a SACK chunk.
///
/// Param:
/// value - []const u8 (chunk value, so everything after the 4-byte chunk header)
///
/// Return:
/// - Sack borrowing `value`
/// - Error.ZixWebrtc_SctpSack_Truncated if the body is shorter than the counts in its own header
///   claim
pub fn read(value: []const u8) Error!Sack {
    if (value.len < FIXED_LEN) return Error.ZixWebrtc_SctpSack_Truncated;

    const gap_block_count = std.mem.readInt(u16, value[8..10], .big);
    const duplicate_count = std.mem.readInt(u16, value[10..12], .big);

    const blocks_len = @as(usize, gap_block_count) * GAP_BLOCK_LEN;
    const duplicates_len = @as(usize, duplicate_count) * DUPLICATE_LEN;

    if (value.len < FIXED_LEN + blocks_len +
        duplicates_len) return Error.ZixWebrtc_SctpSack_Truncated;

    return .{
        .cumulative_tsn_ack = std.mem.readInt(u32, value[0..4], .big),
        .advertised_rwnd = std.mem.readInt(u32, value[4..8], .big),
        .gap_block_count = gap_block_count,
        .duplicate_count = duplicate_count,
        .blocks = value[FIXED_LEN..][0..blocks_len],
        .duplicates = value[FIXED_LEN + blocks_len ..][0..duplicates_len],
    };
}

/// Write a SACK chunk value.
///
/// Note:
/// - The two lists are written in the order the wire format fixes: every gap block, then every
///   duplicate. Taking both up front is what keeps that order out of the caller's hands.
///
/// Param:
/// out - []u8 (buffer to write into, from its start)
/// fields - Fields
///
/// Return:
/// - []const u8 chunk value
/// - Error.ZixWebrtc_SctpSack_TooManyEntries if either list is longer than 65535
/// - Error.ZixWebrtc_SctpSack_NoSpace if the buffer cannot hold the fixed fields and both lists
pub fn write(out: []u8, fields: Fields) Error![]const u8 {
    if (fields.gap_blocks.len > std.math.maxInt(
        u16,
    )) return Error.ZixWebrtc_SctpSack_TooManyEntries;
    if (fields.duplicates.len > std.math.maxInt(
        u16,
    )) return Error.ZixWebrtc_SctpSack_TooManyEntries;

    const total = valueLen(fields.gap_blocks.len, fields.duplicates.len);

    if (out.len < total) return Error.ZixWebrtc_SctpSack_NoSpace;

    std.mem.writeInt(u32, out[0..4], fields.cumulative_tsn_ack, .big);
    std.mem.writeInt(u32, out[4..8], fields.advertised_rwnd, .big);
    std.mem.writeInt(u16, out[8..10], @intCast(fields.gap_blocks.len), .big);
    std.mem.writeInt(u16, out[10..12], @intCast(fields.duplicates.len), .big);

    var at: usize = FIXED_LEN;

    for (fields.gap_blocks) |block| {
        std.mem.writeInt(u16, out[at..][0..2], block.start, .big);
        std.mem.writeInt(u16, out[at + 2 ..][0..2], block.end, .big);
        at += GAP_BLOCK_LEN;
    }

    for (fields.duplicates) |tsn| {
        std.mem.writeInt(u32, out[at..][0..4], tsn, .big);
        at += DUPLICATE_LEN;
    }

    return out[0..total];
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: sack write, a plain acknowledgement with no gaps round trips" {
    var buf: [32]u8 = undefined;
    const value = try write(&buf, .{
        .cumulative_tsn_ack = 100,
        .advertised_rwnd = 65536,
    });

    try std.testing.expectEqual(FIXED_LEN, value.len);

    const parsed = try read(value);

    try std.testing.expectEqual(@as(u32, 100), parsed.cumulative_tsn_ack);
    try std.testing.expectEqual(@as(u32, 65536), parsed.advertised_rwnd);
    try std.testing.expectEqual(@as(u16, 0), parsed.gap_block_count);
    try std.testing.expectEqual(@as(u16, 0), parsed.duplicate_count);
    try std.testing.expectEqual(@as(u32, 100), parsed.highestTsnAcked());
}

test "zix webrtc sctp: sack write, the RFC 9260 worked example encodes as the RFC states" {
    // TSNs 10, 11, 12, 14, 15, 17 arrived, so 13 and 16 are the holes.
    var buf: [32]u8 = undefined;
    const value = try write(&buf, .{
        .cumulative_tsn_ack = 12,
        .advertised_rwnd = 4660,
        .gap_blocks = &.{ .{
            .start = 2,
            .end = 3,
        }, .{
            .start = 5,
            .end = 5,
        } },
    });

    const parsed = try read(value);

    try std.testing.expectEqual(@as(u32, 12), parsed.cumulative_tsn_ack);
    try std.testing.expectEqual(@as(u32, 4660), parsed.advertised_rwnd);
    try std.testing.expectEqual(@as(u16, 2), parsed.gap_block_count);

    const first = parsed.gapBlock(0).?;
    try std.testing.expectEqual(@as(u32, 14), first.firstTsn(parsed.cumulative_tsn_ack));
    try std.testing.expectEqual(@as(u32, 15), first.lastTsn(parsed.cumulative_tsn_ack));

    const second = parsed.gapBlock(1).?;
    try std.testing.expectEqual(@as(u32, 17), second.firstTsn(parsed.cumulative_tsn_ack));
    try std.testing.expectEqual(@as(u32, 17), second.lastTsn(parsed.cumulative_tsn_ack));

    try std.testing.expectEqual(@as(u32, 17), parsed.highestTsnAcked());
}

test "zix webrtc sctp: sack read, the worked example says exactly which TSNs are missing" {
    var buf: [32]u8 = undefined;
    const value = try write(&buf, .{
        .cumulative_tsn_ack = 12,
        .advertised_rwnd = 4660,
        .gap_blocks = &.{ .{
            .start = 2,
            .end = 3,
        }, .{
            .start = 5,
            .end = 5,
        } },
    });

    const parsed = try read(value);

    for ([_]u32{ 10, 11, 12, 14, 15, 17 }) |tsn| {
        try std.testing.expect(parsed.acknowledges(tsn));
    }

    try std.testing.expect(!parsed.acknowledges(13));
    try std.testing.expect(!parsed.acknowledges(16));
    try std.testing.expect(!parsed.acknowledges(18));
}

test "zix webrtc sctp: sack read, gap offsets are added to the cumulative TSN across a wrap" {
    var buf: [32]u8 = undefined;
    const value = try write(&buf, .{
        .cumulative_tsn_ack = 0xFFFFFFFE,
        .advertised_rwnd = 1500,
        .gap_blocks = &.{.{
            .start = 2,
            .end = 4,
        }},
    });

    const parsed = try read(value);
    const block = parsed.gapBlock(0).?;

    // Reading the offsets as absolute TSNs would point at 2 through 4 instead.
    try std.testing.expectEqual(@as(u32, 0), block.firstTsn(parsed.cumulative_tsn_ack));
    try std.testing.expectEqual(@as(u32, 2), block.lastTsn(parsed.cumulative_tsn_ack));
    try std.testing.expect(parsed.acknowledges(1));
    try std.testing.expect(!parsed.acknowledges(0xFFFFFFFF));
}

test "zix webrtc sctp: sack write, duplicates follow the gap blocks" {
    var buf: [64]u8 = undefined;
    const value = try write(&buf, .{
        .cumulative_tsn_ack = 50,
        .advertised_rwnd = 8192,
        .gap_blocks = &.{.{
            .start = 2,
            .end = 2,
        }},
        .duplicates = &.{ 48, 48, 49 },
    });

    try std.testing.expectEqual(valueLen(1, 3), value.len);

    const parsed = try read(value);

    try std.testing.expectEqual(@as(u16, 1), parsed.gap_block_count);
    try std.testing.expectEqual(@as(u16, 3), parsed.duplicate_count);
    try std.testing.expectEqual(@as(u32, 48), parsed.duplicate(0).?);
    try std.testing.expectEqual(@as(u32, 48), parsed.duplicate(1).?);
    try std.testing.expectEqual(@as(u32, 49), parsed.duplicate(2).?);
    try std.testing.expect(parsed.duplicate(3) == null);
}

test "zix webrtc sctp: sack read, a TSN at or below the cumulative ack is acknowledged" {
    var buf: [32]u8 = undefined;
    const value = try write(&buf, .{
        .cumulative_tsn_ack = 100,
        .advertised_rwnd = 1500,
    });

    const parsed = try read(value);

    try std.testing.expect(parsed.acknowledges(100));
    try std.testing.expect(parsed.acknowledges(1));
    try std.testing.expect(!parsed.acknowledges(101));
}

test "zix webrtc sctp: sack read, an index past either list returns nothing" {
    var buf: [32]u8 = undefined;
    const value = try write(&buf, .{
        .cumulative_tsn_ack = 5,
        .advertised_rwnd = 1500,
    });

    const parsed = try read(value);

    try std.testing.expect(parsed.gapBlock(0) == null);
    try std.testing.expect(parsed.duplicate(0) == null);
}

test "zix webrtc sctp: sack read, a body shorter than the fixed fields errors" {
    const short: [11]u8 = @splat(0);

    try std.testing.expectError(error.ZixWebrtc_SctpSack_Truncated, read(&short));
}

test "zix webrtc sctp: sack read, a block count larger than the body errors" {
    var buf: [32]u8 = undefined;
    const value = try write(&buf, .{
        .cumulative_tsn_ack = 5,
        .advertised_rwnd = 1500,
    });

    std.mem.writeInt(u16, buf[8..10], 4, .big);

    try std.testing.expectError(error.ZixWebrtc_SctpSack_Truncated, read(value));
}

test "zix webrtc sctp: sack read, a duplicate count larger than the body errors" {
    var buf: [64]u8 = undefined;
    const value = try write(&buf, .{
        .cumulative_tsn_ack = 5,
        .advertised_rwnd = 1500,
        .gap_blocks = &.{.{
            .start = 1,
            .end = 1,
        }},
    });

    std.mem.writeInt(u16, buf[10..12], 9, .big);

    try std.testing.expectError(error.ZixWebrtc_SctpSack_Truncated, read(value));
}

test "zix webrtc sctp: sack write, a buffer too small errors" {
    var buf: [FIXED_LEN]u8 = undefined;

    try std.testing.expectError(error.ZixWebrtc_SctpSack_NoSpace, write(&buf, .{
        .cumulative_tsn_ack = 1,
        .advertised_rwnd = 1500,
        .gap_blocks = &.{.{
            .start = 1,
            .end = 1,
        }},
    }));
}

test "zix webrtc sctp: sack read, trailing bytes past the lists are ignored" {
    var buf: [40]u8 = undefined;
    const value = try write(&buf, .{
        .cumulative_tsn_ack = 7,
        .advertised_rwnd = 1500,
    });
    _ = value;

    // A peer that padded past the last list must not turn into a parse failure.
    const parsed = try read(buf[0 .. FIXED_LEN + 4]);

    try std.testing.expectEqual(@as(u32, 7), parsed.cumulative_tsn_ack);
}

