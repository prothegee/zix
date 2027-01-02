//! ZIX Webrtc sctp packet
//!
//! ### file: src/zix/udp/webrtc/sctp/packet.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! SCTP packet: common header plus bundled chunks (RFC 9260 3, 3.1).
//!
//! ### note:
//!
//! - Under DTLS the packet is the whole payload of one record (RFC 8261 3), so there is no
//!   framing question here. One record in, one packet out.
//! - Parsing checks the checksum. RFC 9260 6.8 says a packet that fails is discarded silently,
//!   and doing it inside `parse` means no caller can forget. DTLS has already authenticated the
//!   bytes by this point, so a mismatch means a broken sender rather than an attacker.
//! - The verification tag is not checked here. Which tag is correct depends on the chunks the
//!   packet carries (an INIT carries zero, an ABORT may reflect the peer's), so that rule lives
//!   with the association.
//! - Bundling is the sender's choice, with one restriction: INIT, INIT ACK, and SHUTDOWN
//!   COMPLETE travel alone. `mustTravelAlone` states it, and the association enforces it.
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
const checksum = @import("checksum.zig");
const chunk = @import("chunk.zig");

// --------------------------------------------------------- //
// Private:

/// Map a chunk error onto the same condition of this module.
fn chunkError(err: chunk.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_SctpChunk_BadLength => Error.ZixWebrtc_SctpPacket_BadLength,
        error.ZixWebrtc_SctpChunk_NoSpace => Error.ZixWebrtc_SctpPacket_NoSpace,
        error.ZixWebrtc_SctpChunk_Truncated => Error.ZixWebrtc_SctpPacket_Truncated,
    };
}

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// The CRC32c in the header does not match the bytes.
    ZixWebrtc_SctpPacket_BadChecksum,
    /// A chunk claims a length below the chunk header size.
    ZixWebrtc_SctpPacket_BadLength,
    /// A common header with no chunks after it, which RFC 9260 3 does not allow.
    ZixWebrtc_SctpPacket_Empty,
    /// The output buffer cannot hold what was asked for.
    ZixWebrtc_SctpPacket_NoSpace,
    /// Fewer bytes than the common header needs.
    ZixWebrtc_SctpPacket_ShortHeader,
    /// A chunk runs past the end of the packet.
    ZixWebrtc_SctpPacket_Truncated,
};

/// Source port, destination port, verification tag, checksum.
pub const COMMON_HEADER_LEN: usize = 12;

/// Offset of the verification tag inside the common header.
pub const VERIFICATION_TAG_OFFSET: usize = 4;

/// A parsed packet, borrowing the bytes it was read from.
pub const Packet = @import("packet/Packet.zig");

/// Builds a packet into a caller buffer.
pub const Writer = @import("packet/Writer.zig");

/// Whether a chunk type has to be the only chunk in its packet (RFC 9260 3).
///
/// Param:
/// kind - chunk.Type
///
/// Return:
/// - bool
pub fn mustTravelAlone(kind: chunk.Type) bool {
    return switch (kind) {
        .INIT, .INIT_ACK, .SHUTDOWN_COMPLETE => true,
        else => false,
    };
}

/// Read a packet.
///
/// Note:
/// - Checks the length, the checksum, and the framing of every chunk, in that order. Once this
///   returns, walking the chunks cannot fail.
///
/// Param:
/// datagram - []const u8 (payload of one DTLS record)
///
/// Return:
/// - Packet borrowing `datagram`
/// - Error.ZixWebrtc_SctpPacket_ShortHeader, Error.ZixWebrtc_SctpPacket_BadChecksum,
///   Error.ZixWebrtc_SctpPacket_Empty, Error.ZixWebrtc_SctpPacket_Truncated,
///   Error.ZixWebrtc_SctpPacket_BadLength
pub fn parse(datagram: []const u8) Error!Packet {
    if (datagram.len < COMMON_HEADER_LEN) return Error.ZixWebrtc_SctpPacket_ShortHeader;
    if (datagram.len == COMMON_HEADER_LEN) return Error.ZixWebrtc_SctpPacket_Empty;
    if (!checksum.verify(datagram)) return Error.ZixWebrtc_SctpPacket_BadChecksum;

    chunk.validate(datagram[COMMON_HEADER_LEN..]) catch |err| return chunkError(err);

    return .{
        .source_port = std.mem.readInt(u16, datagram[0..2], .big),
        .destination_port = std.mem.readInt(u16, datagram[2..4], .big),
        .verification_tag = std.mem.readInt(u32, datagram[4..8], .big),
        .bytes = datagram,
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: packet parse, fewer bytes than the common header errors" {
    const short: [11]u8 = @splat(0);

    try std.testing.expectError(error.ZixWebrtc_SctpPacket_ShortHeader, parse(&short));
}

test "zix webrtc sctp: packet bundling, only the three solitary chunk types report it" {
    try std.testing.expect(mustTravelAlone(.INIT));
    try std.testing.expect(mustTravelAlone(.INIT_ACK));
    try std.testing.expect(mustTravelAlone(.SHUTDOWN_COMPLETE));
    try std.testing.expect(!mustTravelAlone(.DATA));
    try std.testing.expect(!mustTravelAlone(.COOKIE_ECHO));
    try std.testing.expect(!mustTravelAlone(.ABORT));
}

