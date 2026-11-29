//! ZIX Http3 h3 qpack qpack dynamic
//!
//! ### file: src/zix/udp/http3/h3/qpack/qpack_dynamic.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The QPACK dynamic half (RFC 9204 3.2, 4.4, 4.5.1, 6): entry sizes, the Required
//! Insert Count and Base transforms, and the decoder stream instructions.
//!
//! ### note:
//!
//! Tested but not wired, as in the old tree: the serve path advertises capacity 0
//! and uses the static table only.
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
const qpack = @import("qpack.zig");

// --------------------------------------------------------- //
// Private:

/// Decode a prefixed integer, translated into this module's set.
fn prefixedInt(data: []const u8, prefix_bits: u4) Error!qpack.IntResult {
    return qpack.decodePrefixedInt(data, prefix_bits) catch |err| switch (err) {
        error.ZixHttp3_Qpack_Truncated => Error.ZixHttp3_QpackDynamic_Truncated,
        error.ZixHttp3_Qpack_IntegerOverflow => Error.ZixHttp3_QpackDynamic_IntegerOverflow,
        error.ZixHttp3_Qpack_NotIndexed => Error.ZixHttp3_QpackDynamic_NotIndexed,
        error.ZixHttp3_Qpack_NotLiteralNameRef => Error.ZixHttp3_QpackDynamic_NotLiteralNameRef,
    };
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// An EncodedInsertCount no encoder could produce: QPACK_DECOMPRESSION_FAILED
    ZixHttp3_QpackDynamic_DecompressionFailed,
    /// The input ends inside the instruction
    ZixHttp3_QpackDynamic_Truncated,
    /// An Insert Count Increment of zero: QPACK_DECODER_STREAM_ERROR
    ZixHttp3_QpackDynamic_DecoderStreamError,
    /// A prefixed integer past 2^63
    ZixHttp3_QpackDynamic_IntegerOverflow,
    /// E.Q.: ZixHttp3_Qpack_NotIndexed, never returned by the integer decode
    ZixHttp3_QpackDynamic_NotIndexed,
    /// E.Q.: ZixHttp3_Qpack_NotLiteralNameRef, never returned by the integer decode
    ZixHttp3_QpackDynamic_NotLiteralNameRef,
};

/// One dynamic table entry.
pub const DynEntry = @import("DynEntry.zig");

/// The dynamic table.
pub const DynamicTable = @import("DynamicTable.zig");

/// One decoder stream instruction.
pub const DecoderInstruction = @import("decoder_instruction.zig").DecoderInstruction;

/// The QPACK error codes.
pub const QpackError = @import("qpack_error.zig").QpackError;

/// The per entry overhead of the size accounting (RFC 9204 3.2.1).
pub const ENTRY_OVERHEAD: usize = 32;

/// The size of an entry (RFC 9204 3.2.1): name + value + 32, unencoded lengths.
///
/// Param:
/// name - []const u8 (the entry name)
/// value - []const u8 (the entry value)
///
/// Return:
/// - usize (the size in bytes)
pub fn entrySize(name: []const u8, value: []const u8) usize {
    return name.len + value.len + ENTRY_OVERHEAD;
}

/// Encode a Required Insert Count for the wire (RFC 9204 4.5.1.1).
///
/// Note:
/// - `max_entries` must be above 0 when `ric` is, a dynamic reference needs a
///   dynamic table.
///
/// Param:
/// ric - u64 (the Required Insert Count)
/// max_entries - u64 (MaxEntries of the table)
///
/// Return:
/// - u64 (0 for 0, else ric mod 2 MaxEntries plus 1)
pub fn encodeRequiredInsertCount(ric: u64, max_entries: u64) u64 {
    if (ric == 0) return 0;

    return (ric % (2 * max_entries)) + 1;
}

/// Rebuild the Required Insert Count from the wire value (RFC 9204 4.5.1.1).
///
/// Param:
/// encoded - u64 (the EncodedInsertCount)
/// total_inserts - u64 (the decoder's inserts so far)
/// max_entries - u64 (MaxEntries of the table)
///
/// Return:
/// - u64 (the Required Insert Count)
/// - Error.ZixHttp3_QpackDynamic_DecompressionFailed on a value no encoder makes
pub fn decodeRequiredInsertCount(encoded: u64, total_inserts: u64, max_entries: u64) Error!u64 {
    if (encoded == 0) return 0;

    const full_range = 2 * max_entries;
    if (encoded > full_range) return Error.ZixHttp3_QpackDynamic_DecompressionFailed;

    const max_value = total_inserts + max_entries;
    const max_wrapped = (max_value / full_range) * full_range;
    var ric = max_wrapped + encoded - 1;

    if (ric > max_value) {
        if (ric <= full_range) return Error.ZixHttp3_QpackDynamic_DecompressionFailed;

        ric -= full_range;
    }
    if (ric == 0) return Error.ZixHttp3_QpackDynamic_DecompressionFailed;

    return ric;
}

/// Resolve the Base (RFC 9204 4.5.1.2): Sign 0 adds Delta Base, Sign 1 subtracts
/// Delta Base and one.
///
/// Param:
/// ric - i64 (the Required Insert Count)
/// sign - bool (the Sign bit)
/// delta_base - i64 (the Delta Base)
///
/// Return:
/// - i64 (the Base)
pub fn resolveBase(ric: i64, sign: bool, delta_base: i64) i64 {
    return if (sign) ric - delta_base - 1 else ric + delta_base;
}

/// Encode a Section Acknowledgment (RFC 9204 4.4.1): '1', a 7-bit stream ID.
///
/// Param:
/// out - []u8 (the destination)
/// stream_id - u64 (the stream ID)
///
/// Return:
/// - usize (the bytes written)
pub fn encodeSectionAck(out: []u8, stream_id: u64) usize {
    return qpack.encodePrefixedInt(out, 7, 0x80, stream_id);
}

/// Encode a Stream Cancellation (RFC 9204 4.4.2): '01', a 6-bit stream ID.
///
/// Param:
/// out - []u8 (the destination)
/// stream_id - u64 (the stream ID)
///
/// Return:
/// - usize (the bytes written)
pub fn encodeStreamCancel(out: []u8, stream_id: u64) usize {
    return qpack.encodePrefixedInt(out, 6, 0x40, stream_id);
}

/// Encode an Insert Count Increment (RFC 9204 4.4.3): '00', a 6-bit increment.
///
/// Param:
/// out - []u8 (the destination)
/// increment - u64 (the increment)
///
/// Return:
/// - usize (the bytes written)
pub fn encodeInsertCountIncrement(out: []u8, increment: u64) usize {
    return qpack.encodePrefixedInt(out, 6, 0x00, increment);
}

/// Decode one decoder stream instruction (RFC 9204 4.4) by its leading bits.
///
/// Param:
/// data - []const u8 (the input, from the instruction's first byte)
///
/// Return:
/// - DecoderInstruction (the instruction)
/// - Error.ZixHttp3_QpackDynamic_DecoderStreamError on an increment of zero
/// - Error.ZixHttp3_QpackDynamic_Truncated or IntegerOverflow on a cut integer
pub fn decodeDecoderInstruction(data: []const u8) Error!DecoderInstruction {
    if (data.len == 0) return Error.ZixHttp3_QpackDynamic_Truncated;

    const first = data[0];
    if (first & 0x80 != 0) {
        return .{
            .section_ack = (try prefixedInt(data, 7)).value,
        };
    }
    if (first & 0x40 != 0) {
        return .{
            .stream_cancel = (try prefixedInt(data, 6)).value,
        };
    }

    const increment = (try prefixedInt(data, 6)).value;
    if (increment == 0) return Error.ZixHttp3_QpackDynamic_DecoderStreamError;

    return .{
        .insert_count_increment = increment,
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testHex(comptime text: []const u8) [text.len / 2]u8 {
    const bytes = comptime blk: {
        var buf: [text.len / 2]u8 = undefined;
        _ = std.fmt.hexToBytes(&buf, text) catch |err| switch (err) {
            error.InvalidCharacter,
            error.InvalidLength,
            error.NoSpaceLeft,
            => @compileError("malformed test hex"),
        };

        break :blk buf;
    };

    return bytes;
}

test "zix http3 h3 qpack: qpack dynamic, entrySize adds the 32-byte overhead" {
    try std.testing.expectEqual(@as(usize, 38), entrySize("foo", "bar"));
    try std.testing.expectEqual(@as(usize, 32), entrySize("", ""));
}

test "zix http3 h3 qpack: qpack dynamic, encodeRequiredInsertCount follows RFC 9204 4.5.1.1" {
    try std.testing.expectEqual(@as(u64, 0), encodeRequiredInsertCount(0, 3));
    try std.testing.expectEqual(@as(u64, 4), encodeRequiredInsertCount(9, 3));
}

test "zix http3 h3 qpack: qpack dynamic, decodeRequiredInsertCount rebuilds the count" {
    try std.testing.expectEqual(@as(u64, 9), try decodeRequiredInsertCount(4, 10, 3));
    try std.testing.expectEqual(@as(u64, 0), try decodeRequiredInsertCount(0, 10, 3));
}

test "zix http3 h3 qpack: qpack dynamic, an impossible count is DecompressionFailed" {
    try std.testing.expectError(
        Error.ZixHttp3_QpackDynamic_DecompressionFailed,
        decodeRequiredInsertCount(7, 10, 3),
    );
}

test "zix http3 h3 qpack: qpack dynamic, a count without a table is DecompressionFailed" {
    try std.testing.expectError(
        Error.ZixHttp3_QpackDynamic_DecompressionFailed,
        decodeRequiredInsertCount(1, 0, 0),
    );
}

test "zix http3 h3 qpack: qpack dynamic, resolveBase follows RFC 9204 4.5.1.2" {
    try std.testing.expectEqual(@as(i64, 9), resolveBase(9, false, 0));
    try std.testing.expectEqual(@as(i64, 6), resolveBase(9, true, 2));
}

test "zix http3 h3 qpack: qpack dynamic, encodes the decoder instructions" {
    var buf: [16]u8 = undefined;

    try std.testing.expectEqualSlices(u8, &testHex("84"), buf[0..encodeSectionAck(&buf, 4)]);
    try std.testing.expectEqualSlices(u8, &testHex("ff49"), buf[0..encodeSectionAck(&buf, 200)]);
    try std.testing.expectEqualSlices(u8, &testHex("48"), buf[0..encodeStreamCancel(&buf, 8)]);
    try std.testing.expectEqualSlices(
        u8,
        &testHex("0a"),
        buf[0..encodeInsertCountIncrement(&buf, 10)],
    );
}

test "zix http3 h3 qpack: qpack dynamic, decodes the decoder instructions" {
    try std.testing.expectEqual(
        @as(u64, 4),
        (try decodeDecoderInstruction(&testHex("84"))).section_ack,
    );
    try std.testing.expectEqual(
        @as(u64, 200),
        (try decodeDecoderInstruction(&testHex("ff49"))).section_ack,
    );
    try std.testing.expectEqual(
        @as(u64, 8),
        (try decodeDecoderInstruction(&testHex("48"))).stream_cancel,
    );
    try std.testing.expectEqual(
        @as(u64, 10),
        (try decodeDecoderInstruction(&testHex("0a"))).insert_count_increment,
    );
}

test "zix http3 h3 qpack: qpack dynamic, an increment of zero is DecoderStreamError" {
    try std.testing.expectError(
        Error.ZixHttp3_QpackDynamic_DecoderStreamError,
        decodeDecoderInstruction(&testHex("00")),
    );
}

test "zix http3 h3 qpack: qpack dynamic, a cut instruction is Truncated" {
    try std.testing.expectError(
        Error.ZixHttp3_QpackDynamic_Truncated,
        decodeDecoderInstruction(&testHex("ff")),
    );
    try std.testing.expectError(
        Error.ZixHttp3_QpackDynamic_Truncated,
        decodeDecoderInstruction(""),
    );
}

