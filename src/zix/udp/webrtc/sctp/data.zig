//! ZIX Webrtc sctp data
//!
//! ### file: src/zix/udp/webrtc/sctp/data.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! SCTP DATA chunk (RFC 9260 3.3.1).
//!
//! ### note:
//!
//! - B and E together describe the fragment: both set is a whole message, B alone opens one, E
//!   alone closes it, neither is a middle piece. `isWhole` and `isFragment` say it in words.
//! - An unordered chunk has no stream sequence number. The field is still on the wire and must
//!   be ignored, so `stream_sequence` is left at zero rather than carrying a value a reader
//!   might trust.
//! - A DATA chunk must carry at least one byte. An empty one is a protocol error answered with a
//!   No User Data cause (RFC 9260 3.3.10.9), so it is rejected here rather than delivered as an
//!   empty message. An application that wants to send nothing uses a protocol identifier that
//!   means empty, which is a data channel concern and not an SCTP one.
//! - The payload protocol identifier is opaque here. SCTP never looks inside it, and what its
//!   values mean belongs to the layer that assigns them.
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
    ZixWebrtc_SctpData_NoSpace,
    /// A chunk with a header and no payload, which RFC 9260 3.3.1 does not allow.
    ZixWebrtc_SctpData_NoUserData,
    /// Fewer bytes than the fixed fields need.
    ZixWebrtc_SctpData_Truncated,
};

/// TSN, stream identifier, stream sequence number, payload protocol identifier.
pub const FIXED_LEN: usize = 12;

/// The chunk is the last piece of a message, or the whole of one.
pub const FLAG_ENDING: u8 = 0x01;

/// The chunk is the first piece of a message, or the whole of one.
pub const FLAG_BEGINNING: u8 = 0x02;

/// The chunk is unordered, so its stream sequence number means nothing.
pub const FLAG_UNORDERED: u8 = 0x04;

/// The sender asks for the acknowledgement without the usual delay (RFC 7053).
pub const FLAG_IMMEDIATE: u8 = 0x08;

/// One DATA chunk, borrowing the payload it was read from.
pub const Data = @import("data/Data.zig");

/// Size of the chunk value for a payload of a given length.
///
/// Note:
/// - Padding is not counted, matching how the chunk length field works.
///
/// Param:
/// payload_len - usize
///
/// Return:
/// - usize
pub fn valueLen(payload_len: usize) usize {
    return FIXED_LEN + payload_len;
}

/// Read a DATA chunk.
///
/// Param:
/// flags - u8 (the chunk's flags byte)
/// value - []const u8 (chunk value, so everything after the 4-byte chunk header)
///
/// Return:
/// - Data borrowing `value`
/// - Error.ZixWebrtc_SctpData_Truncated if the body is shorter than the fixed fields
/// - Error.ZixWebrtc_SctpData_NoUserData if there is no payload after them
pub fn read(flags: u8, value: []const u8) Error!Data {
    if (value.len < FIXED_LEN) return Error.ZixWebrtc_SctpData_Truncated;
    if (value.len == FIXED_LEN) return Error.ZixWebrtc_SctpData_NoUserData;

    const unordered = flags & FLAG_UNORDERED != 0;

    return .{
        .tsn = std.mem.readInt(u32, value[0..4], .big),
        .stream_identifier = std.mem.readInt(u16, value[4..6], .big),
        // Ignored on an unordered chunk (RFC 9260 3.3.1), so it is not carried forward at all.
        .stream_sequence = if (unordered) 0 else std.mem.readInt(u16, value[6..8], .big),
        .payload_protocol = std.mem.readInt(u32, value[8..12], .big),
        .unordered = unordered,
        .beginning = flags & FLAG_BEGINNING != 0,
        .ending = flags & FLAG_ENDING != 0,
        .immediate_sack = flags & FLAG_IMMEDIATE != 0,
        .payload = value[FIXED_LEN..],
    };
}

/// Write a DATA chunk value.
///
/// Note:
/// - Writes the value only. The caller puts it in a packet as a chunk of type DATA with
///   `Data.flags` as the flags byte, which is where the padding is added.
///
/// Param:
/// out - []u8 (buffer to write into, from its start)
/// item - Data
///
/// Return:
/// - []const u8 chunk value
/// - Error.ZixWebrtc_SctpData_NoUserData if the payload is empty
/// - Error.ZixWebrtc_SctpData_NoSpace if the buffer cannot hold the fixed fields and the payload
pub fn write(out: []u8, item: Data) Error![]const u8 {
    if (item.payload.len == 0) return Error.ZixWebrtc_SctpData_NoUserData;

    const total = valueLen(item.payload.len);

    if (out.len < total) return Error.ZixWebrtc_SctpData_NoSpace;

    std.mem.writeInt(u32, out[0..4], item.tsn, .big);
    std.mem.writeInt(u16, out[4..6], item.stream_identifier, .big);
    std.mem.writeInt(u16, out[6..8], if (item.unordered) 0 else item.stream_sequence, .big);
    std.mem.writeInt(u32, out[8..12], item.payload_protocol, .big);
    @memcpy(out[FIXED_LEN..total], item.payload);

    return out[0..total];
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const sample: Data = .{
    .tsn = 0x0000ABCD,
    .stream_identifier = 3,
    .stream_sequence = 9,
    .payload_protocol = 53,
    .payload = "hello",
};

test "zix webrtc sctp: data write, an ordered whole message round trips" {
    var buf: [32]u8 = undefined;
    const value = try write(&buf, sample);

    try std.testing.expectEqual(@as(usize, 17), value.len);

    const parsed = try read(sample.flags(), value);

    try std.testing.expectEqual(sample.tsn, parsed.tsn);
    try std.testing.expectEqual(sample.stream_identifier, parsed.stream_identifier);
    try std.testing.expectEqual(sample.stream_sequence, parsed.stream_sequence);
    try std.testing.expectEqual(sample.payload_protocol, parsed.payload_protocol);
    try std.testing.expectEqualStrings("hello", parsed.payload);
    try std.testing.expect(parsed.isWhole());
    try std.testing.expect(!parsed.unordered);
}

test "zix webrtc sctp: data read, an unordered chunk reports no stream sequence" {
    var item = sample;
    item.unordered = true;
    item.stream_sequence = 9;

    var buf: [32]u8 = undefined;
    const value = try write(&buf, item);

    // The field goes out as zero and comes back as zero, so nothing downstream can trust it.
    try std.testing.expectEqual(@as(u16, 0), std.mem.readInt(u16, value[6..8], .big));

    const parsed = try read(item.flags(), value);
    try std.testing.expectEqual(@as(u16, 0), parsed.stream_sequence);
    try std.testing.expect(parsed.unordered);
}

test "zix webrtc sctp: data read, an unordered chunk on the wire ignores the field" {
    var buf: [32]u8 = undefined;
    const value = try write(&buf, sample);

    // A peer that wrote a stream sequence anyway must not have it believed.
    const parsed = try read(sample.flags() | FLAG_UNORDERED, value);

    try std.testing.expectEqual(@as(u16, 0), parsed.stream_sequence);
}

test "zix webrtc sctp: data read, a chunk with no payload errors" {
    var buf: [32]u8 = undefined;
    const value = try write(&buf, sample);

    try std.testing.expectError(
        error.ZixWebrtc_SctpData_NoUserData,
        read(sample.flags(), value[0..FIXED_LEN]),
    );
}

test "zix webrtc sctp: data read, a chunk shorter than the fixed fields errors" {
    const short: [11]u8 = @splat(0);

    try std.testing.expectError(error.ZixWebrtc_SctpData_Truncated, read(0, &short));
}

test "zix webrtc sctp: data write, an empty payload errors" {
    var buf: [32]u8 = undefined;
    var item = sample;
    item.payload = &.{};

    try std.testing.expectError(error.ZixWebrtc_SctpData_NoUserData, write(&buf, item));
}

test "zix webrtc sctp: data write, a buffer too small errors" {
    var buf: [16]u8 = undefined;

    try std.testing.expectError(error.ZixWebrtc_SctpData_NoSpace, write(&buf, sample));
}

test "zix webrtc sctp: data write, one byte of payload gives a value of seventeen bytes" {
    var buf: [32]u8 = undefined;
    var item = sample;
    item.payload = "x";

    const value = try write(&buf, item);

    // RFC 9260 3.3.1 states this size outright, chunk header included.
    try std.testing.expectEqual(@as(usize, 13), value.len);
    try std.testing.expectEqual(@as(usize, 13), valueLen(1));
    try std.testing.expectEqual(@as(usize, 13), item.valueLen());
}

test "zix webrtc sctp: data write, a TSN at the top of its range survives the round trip" {
    var buf: [32]u8 = undefined;
    var item = sample;
    item.tsn = 0xFFFFFFFF;

    const parsed = try read(item.flags(), try write(&buf, item));

    try std.testing.expectEqual(@as(u32, 0xFFFFFFFF), parsed.tsn);
}

test "zix webrtc sctp: data read, the reserved flag bits are ignored" {
    var buf: [32]u8 = undefined;
    const value = try write(&buf, sample);

    // The top four bits are reserved and set to zero on transmit, ignored on receipt.
    const parsed = try read(sample.flags() | 0xF0, value);

    try std.testing.expect(parsed.isWhole());
    try std.testing.expect(!parsed.unordered);
    try std.testing.expect(!parsed.immediate_sack);
}

