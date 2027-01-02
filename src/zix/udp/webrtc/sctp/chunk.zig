//! ZIX Webrtc sctp chunk
//!
//! ### file: src/zix/udp/webrtc/sctp/chunk.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! SCTP chunk framing (RFC 9260 3.2).
//!
//! ### note:
//!
//! - What each chunk's value means is decoded elsewhere, one file per chunk family. This file
//!   only knows where a chunk starts and ends.
//! - The length field does NOT count the padding that follows, so a chunk of length 5 occupies 8
//!   bytes. The final chunk of a packet is allowed to arrive without its padding (RFC 9260 3.2),
//!   and a receiver that insists on it rejects packets other implementations happily send.
//! - `validate` checks the whole region before anything is read out of it, which is what lets
//!   `Iterator.next` return without an error union. A packet whose framing is broken is
//!   discarded whole, so there is nothing to report per chunk.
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
    /// A chunk length below the header size, which cannot be right at any type.
    ZixWebrtc_SctpChunk_BadLength,
    /// The region has no room for another chunk header.
    ZixWebrtc_SctpChunk_NoSpace,
    /// A chunk claims to run past the end of the region.
    ZixWebrtc_SctpChunk_Truncated,
};

/// Type, flags, and length.
pub const HEADER_LEN: usize = 4;

/// Every chunk starts on a 4-byte boundary (RFC 9260 3.2).
pub const ALIGNMENT: usize = 4;

/// Largest value the length field can hold, so the largest a chunk can be.
pub const MAX_CHUNK_LEN: usize = std.math.maxInt(u16);

/// One chunk, borrowed from the region it was read out of.
pub const Chunk = @import("chunk/Chunk.zig");

/// Walks the chunks of a validated region.
pub const Iterator = @import("chunk/Iterator.zig");

/// Chunk types this build knows (RFC 9260 3.2 Table 1, plus the two extensions in use).
pub const Type = @import("chunk/type.zig").Type;

/// What an endpoint does with a chunk type it does not recognise (RFC 9260 3.2 Table 2).
pub const UnknownAction = @import("chunk/unknown_action.zig").UnknownAction;

/// Size a chunk of `len` bytes occupies once padded to the next 4-byte boundary.
///
/// Param:
/// len - usize (chunk length as the length field states it, header included)
///
/// Return:
/// - usize
pub fn paddedLen(len: usize) usize {
    return std.mem.alignForward(usize, len, ALIGNMENT);
}

/// How many zero bytes follow a chunk of `len` bytes.
///
/// Param:
/// len - usize (chunk length as the length field states it, header included)
///
/// Return:
/// - usize, always 0 to 3
pub fn paddingLen(len: usize) usize {
    return paddedLen(len) - len;
}

/// The handling rule carried in the top two bits of the type number.
///
/// Note:
/// - Applies to types this build does not know. A known type is handled by its own code.
///
/// Param:
/// kind - Type
///
/// Return:
/// - UnknownAction
pub fn unknownAction(kind: Type) UnknownAction {
    return switch (@backingInt(kind) >> 6) {
        0 => .STOP,
        1 => .STOP_AND_REPORT,
        2 => .SKIP,
        else => .SKIP_AND_REPORT,
    };
}

/// Whether this build decodes the chunk type.
///
/// Param:
/// kind - Type
///
/// Return:
/// - bool
pub fn isKnown(kind: Type) bool {
    return switch (kind) {
        .DATA,
        .INIT,
        .INIT_ACK,
        .SACK,
        .HEARTBEAT,
        .HEARTBEAT_ACK,
        .ABORT,
        .SHUTDOWN,
        .SHUTDOWN_ACK,
        .ERROR,
        .COOKIE_ECHO,
        .COOKIE_ACK,
        .ECNE,
        .CWR,
        .SHUTDOWN_COMPLETE,
        .RE_CONFIG,
        .PAD,
        .FORWARD_TSN,
        => true,
        else => false,
    };
}

/// Check that every chunk in a region is framed correctly.
///
/// Note:
/// - Call this once before iterating. `Iterator` trusts the region afterwards.
/// - The last chunk may end without its padding, which is legal and common.
///
/// Param:
/// region - []const u8 (packet bytes after the common header)
///
/// Return:
/// - void
/// - Error.ZixWebrtc_SctpChunk_BadLength if a chunk claims a length below the header size
/// - Error.ZixWebrtc_SctpChunk_Truncated if a chunk runs past the end of the region
pub fn validate(region: []const u8) Error!void {
    var pos: usize = 0;

    while (pos < region.len) {
        if (region.len - pos < HEADER_LEN) return Error.ZixWebrtc_SctpChunk_Truncated;

        const len = std.mem.readInt(u16, region[pos + 2 ..][0..2], .big);

        if (len < HEADER_LEN) return Error.ZixWebrtc_SctpChunk_BadLength;
        if (region.len - pos < len) return Error.ZixWebrtc_SctpChunk_Truncated;

        const advance = paddedLen(len);

        // The final chunk is allowed to arrive without its padding, so a step that would run
        // past the end lands exactly on the end instead.
        pos += if (region.len - pos < advance) region.len - pos else advance;
    }
}

/// Write one whole chunk, header then value then padding.
///
/// Note:
/// - The padding is written even on the last chunk of a packet. Sending it is always correct,
///   and only receiving without it has to be tolerated.
///
/// Param:
/// out - []u8 (buffer to write into, from its start)
/// kind - Type
/// flags - u8 (meaning depends on the type, 0 where the type defines none)
/// value - []const u8 (chunk body, padding excluded)
///
/// Return:
/// - []const u8 covering header, value, and padding
/// - Error.ZixWebrtc_SctpChunk_NoSpace if the buffer cannot hold the padded chunk
/// - Error.ZixWebrtc_SctpChunk_BadLength if the value is too long for the 16-bit length field
pub fn write(out: []u8, kind: Type, flags: u8, value: []const u8) Error![]const u8 {
    const len = HEADER_LEN + value.len;

    if (len > MAX_CHUNK_LEN) return Error.ZixWebrtc_SctpChunk_BadLength;

    const total = paddedLen(len);

    if (out.len < total) return Error.ZixWebrtc_SctpChunk_NoSpace;

    out[0] = @backingInt(kind);
    out[1] = flags;
    std.mem.writeInt(u16, out[2..4], @intCast(len), .big);
    @memcpy(out[HEADER_LEN..][0..value.len], value);
    @memset(out[len..total], 0);

    return out[0..total];
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: chunk padding, a length is rounded up to the next 4-byte boundary" {
    try std.testing.expectEqual(@as(usize, 4), paddedLen(4));
    try std.testing.expectEqual(@as(usize, 8), paddedLen(5));
    try std.testing.expectEqual(@as(usize, 8), paddedLen(7));
    try std.testing.expectEqual(@as(usize, 8), paddedLen(8));

    try std.testing.expectEqual(@as(usize, 0), paddingLen(8));
    try std.testing.expectEqual(@as(usize, 3), paddingLen(5));
}

test "zix webrtc sctp: chunk registry, the known types decode and an unassigned one does not" {
    try std.testing.expect(isKnown(.DATA));
    try std.testing.expect(isKnown(.INIT));
    try std.testing.expect(isKnown(.RE_CONFIG));
    try std.testing.expect(isKnown(.FORWARD_TSN));
    try std.testing.expect(!isKnown(@fromBackingInt(@intCast(99))));
    try std.testing.expect(!isKnown(@fromBackingInt(@intCast(64))));
}

test "zix webrtc sctp: chunk write, a buffer too small for the padding errors" {
    var buf: [8]u8 = undefined;

    // The value needs 9 bytes and the padding takes it to 12, so 8 is short either way.
    try std.testing.expectError(
        error.ZixWebrtc_SctpChunk_NoSpace,
        write(&buf, .COOKIE_ECHO, 0, "abcde"),
    );
}

test "zix webrtc sctp: chunk validate, a length below the header size errors" {
    const region: [4]u8 = .{ 0, 0, 0, 3 };

    try std.testing.expectError(error.ZixWebrtc_SctpChunk_BadLength, validate(&region));
}

test "zix webrtc sctp: chunk validate, a chunk running past the region errors" {
    const region: [4]u8 = .{ 11, 0, 0, 8 };

    try std.testing.expectError(error.ZixWebrtc_SctpChunk_Truncated, validate(&region));
}

test "zix webrtc sctp: chunk validate, a trailing stub too small for a header errors" {
    var buf: [8]u8 = undefined;
    _ = try write(&buf, .COOKIE_ACK, 0, &.{});
    buf[4] = 11;
    buf[5] = 0;

    try std.testing.expectError(error.ZixWebrtc_SctpChunk_Truncated, validate(buf[0..6]));
}

