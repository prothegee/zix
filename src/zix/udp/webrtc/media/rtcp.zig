//! ZIX Webrtc media rtcp
//!
//! ### file: src/zix/udp/webrtc/media/rtcp.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! RTCP compound packet framing (RFC 3550 6.1).
//!
//! ### note:
//!
//! - The length field counts 32-bit WORDS MINUS ONE, so a header-only packet carries a length of
//!   zero and occupies 4 bytes. Reading it as a byte count walks straight off the end.
//! - One datagram can hold several RTCP packets back to back, and a receiver must handle all of
//!   them (RFC 3550 6.1). Stopping after the first drops the reports that follow a sender
//!   report.
//! - RFC 3550 6.1 requires a compound packet to start with a sender or receiver report. That is
//!   checked on request rather than during the walk, because RFC 5506 reduced-size RTCP sends a
//!   lone feedback packet and WebRTC endpoints do use it.
//! - Padding belongs to the LAST packet of a compound and is counted in that packet's own
//!   length, so the walk needs no special case for it.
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

/// What `requireReportFirst` can raise.
pub const CompoundError = error{
    /// The first packet is neither a sender report nor a receiver report (RFC 3550 6.1).
    ZixWebrtc_MediaRtcp_NotAReport,
};

pub const Error = error{
    /// A cause length below the cause header size.
    ZixWebrtc_MediaRtcp_BadLength,
    /// A buffer handed in is too small for what had to go in it.
    ZixWebrtc_MediaRtcp_NoSpace,
    /// A packet claims more bytes than the datagram holds, or the walk does not land on the end.
    ZixWebrtc_MediaRtcp_Truncated,
    /// A version other than 2.
    ZixWebrtc_MediaRtcp_UnsupportedVersion,
};

/// The only RTCP version there is (RFC 3550 6).
pub const VERSION: u2 = 2;

/// Version, count, type, and length.
pub const HEADER_LEN: usize = 4;

/// Bytes needed before the sender identifier can be read.
pub const SENDER_SSRC_LEN: usize = 8;

/// One packet inside a compound, borrowed from the datagram it came in.
pub const Packet = @import("rtcp/Packet.zig");

/// A walk over the packets in one compound datagram.
pub const Iterator = @import("rtcp/Iterator.zig");

/// What kind of control packet this is (RFC 3550 12.1, RFC 4585 6.1, RFC 3611 2).
pub const PacketType = @import("rtcp/packet_type.zig").PacketType;

/// Check a compound datagram and open a walk over it.
///
/// Param:
/// compound - []const u8 (borrowed, must outlive the iterator)
///
/// Return:
/// - Iterator borrowing `compound`
/// - Error.ZixWebrtc_MediaRtcp_Truncated, Error.ZixWebrtc_MediaRtcp_UnsupportedVersion
pub fn begin(compound: []const u8) Error!Iterator {
    try validate(compound);

    return .{ .bytes = compound };
}

/// Bounds-check every packet in a compound datagram.
///
/// Note:
/// - The walk has to land exactly on the end. Trailing bytes are a framing error and not
///   something to pass over, the same rule the STUN and SCTP readers already keep.
///
/// Param:
/// compound - []const u8
///
/// Return:
/// - void
/// - Error.ZixWebrtc_MediaRtcp_Truncated, Error.ZixWebrtc_MediaRtcp_UnsupportedVersion
pub fn validate(compound: []const u8) Error!void {
    if (compound.len < HEADER_LEN) return Error.ZixWebrtc_MediaRtcp_Truncated;

    var at: usize = 0;
    while (at < compound.len) {
        if (at + HEADER_LEN > compound.len) return Error.ZixWebrtc_MediaRtcp_Truncated;

        const version: u2 = @intCast(compound[at] >> 6);

        if (version != VERSION) return Error.ZixWebrtc_MediaRtcp_UnsupportedVersion;

        const total = packetLen(compound[at..]);

        if (at + total > compound.len) return Error.ZixWebrtc_MediaRtcp_Truncated;

        at += total;
    }
}

/// How many packets a compound datagram holds.
///
/// Param:
/// compound - []const u8 (already validated)
///
/// Return:
/// - usize
pub fn count(compound: []const u8) usize {
    var seen: usize = 0;
    var walk = Iterator{ .bytes = compound };

    while (walk.next()) |_| seen += 1;

    return seen;
}

/// The identifier of whoever sent the compound packet (RFC 3550 6.4.1).
///
/// Note:
/// - This is the SSRC SRTCP builds its counter block from (RFC 3711 4.1.1), and it always comes
///   from the FIRST packet of the compound whatever the rest carry.
///
/// Param:
/// compound - []const u8
///
/// Return:
/// - u32
/// - Error.ZixWebrtc_MediaRtcp_Truncated when there is no room for one
pub fn senderSsrc(compound: []const u8) Error!u32 {
    if (compound.len < SENDER_SSRC_LEN) return Error.ZixWebrtc_MediaRtcp_Truncated;

    return std.mem.readInt(u32, compound[4..8], .big);
}

/// Whether a compound packet opens the way RFC 3550 6.1 requires.
///
/// Param:
/// compound - []const u8 (already validated)
///
/// Return:
/// - void
/// - Error.ZixWebrtc_MediaRtcp_NotAReport
pub fn requireReportFirst(compound: []const u8) CompoundError!void {
    var walk = Iterator{ .bytes = compound };
    const first = walk.next() orelse return CompoundError.ZixWebrtc_MediaRtcp_NotAReport;

    switch (first.packet_type) {
        .SR, .RR => {},
        else => return CompoundError.ZixWebrtc_MediaRtcp_NotAReport,
    }
}

/// Write a common header.
///
/// Param:
/// out - []u8 (at least HEADER_LEN bytes)
/// packet_type - PacketType
/// item_count - u5 (report blocks, sources, or a feedback format)
/// body_len - usize (bytes after the header, must be a multiple of 4)
///
/// Return:
/// - void
/// - Error.ZixWebrtc_MediaRtcp_NoSpace, Error.ZixWebrtc_MediaRtcp_BadLength
pub fn writeHeader(
    out: []u8,
    packet_type: PacketType,
    item_count: u5,
    body_len: usize,
) Error!void {
    if (out.len < HEADER_LEN) return Error.ZixWebrtc_MediaRtcp_NoSpace;
    if (body_len % 4 != 0) return Error.ZixWebrtc_MediaRtcp_BadLength;

    const words = (HEADER_LEN + body_len) / 4;

    if (words == 0 or words - 1 > 0xFFFF) return Error.ZixWebrtc_MediaRtcp_BadLength;

    out[0] = (@as(u8, VERSION) << 6) | @as(u8, item_count);
    out[1] = @backingInt(packet_type);

    std.mem.writeInt(u16, out[2..4], @intCast(words - 1), .big);
}

/// How many bytes the packet starting here claims, from its length field.
pub fn packetLen(from: []const u8) usize {
    const words = std.mem.readInt(u16, from[2..4], .big);

    return (@as(usize, words) + 1) * 4;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

/// A receiver report with no report blocks: 4 header bytes plus the sender identifier.
const empty_report: [8]u8 = .{ 0x80, 201, 0x00, 0x01, 0xDE, 0xAD, 0xBE, 0xEF };

/// A source description with one chunk, padded out to a whole number of words.
const sdes: [12]u8 = .{ 0x81, 202, 0x00, 0x02, 0xDE, 0xAD, 0xBE, 0xEF, 0x01, 0x02, 0x41, 0x00 };

test "zix webrtc media: rtcp validate, a lone receiver report is accepted" {
    try validate(&empty_report);

    try std.testing.expectEqual(@as(usize, 1), count(&empty_report));
}

test "zix webrtc media: rtcp validate, the length field counts words minus one" {
    // Length 1 means 2 words, being 8 bytes. Reading it as a byte count would want 1 byte.
    try std.testing.expectEqual(@as(usize, 8), packetLen(&empty_report));

    // A header-only packet carries length 0 and takes 4 bytes.
    const header_only = [_]u8{ 0x80, 201, 0x00, 0x00 };
    try std.testing.expectEqual(@as(usize, 4), packetLen(&header_only));
    try validate(&header_only);
}

test "zix webrtc media: rtcp validate, a packet claiming more than it holds is refused" {
    var short = empty_report;
    std.mem.writeInt(u16, short[2..4], 4, .big);

    try std.testing.expectError(error.ZixWebrtc_MediaRtcp_Truncated, validate(&short));
    try std.testing.expectError(
        error.ZixWebrtc_MediaRtcp_Truncated,
        validate(empty_report[0..3]),
    );
    try std.testing.expectError(error.ZixWebrtc_MediaRtcp_Truncated, validate(&[_]u8{}));
}

test "zix webrtc media: rtcp validate, trailing bytes are a framing error" {
    var buf: [10]u8 = @splat(0);
    @memcpy(buf[0..8], &empty_report);

    try std.testing.expectError(error.ZixWebrtc_MediaRtcp_Truncated, validate(&buf));
}

test "zix webrtc media: rtcp validate, a version other than two is refused" {
    var wrong = empty_report;
    wrong[0] = 0x40;

    try std.testing.expectError(error.ZixWebrtc_MediaRtcp_UnsupportedVersion, validate(&wrong));
}

test "zix webrtc media: rtcp begin, an unregistered packet type still walks" {
    var unknown = empty_report;
    unknown[1] = 250;

    var walk = try begin(&unknown);
    const first = walk.next().?;

    try std.testing.expectEqual(@as(u8, 250), @backingInt(first.packet_type));
}

test "zix webrtc media: rtcp senderSsrc, it comes from the first packet" {
    var buf: [20]u8 = undefined;
    @memcpy(buf[0..8], &empty_report);
    @memcpy(buf[8..20], &sdes);
    std.mem.writeInt(u32, buf[12..16], 0x01020304, .big);

    // The SDES names a different source, and the counter block still uses the first one.
    try std.testing.expectEqual(@as(u32, 0xDEADBEEF), try senderSsrc(&buf));
}

test "zix webrtc media: rtcp senderSsrc, a packet too short to hold one is refused" {
    try std.testing.expectError(
        error.ZixWebrtc_MediaRtcp_Truncated,
        senderSsrc(&[_]u8{ 0x80, 201, 0, 0 }),
    );
}

test "zix webrtc media: rtcp requireReportFirst, a compound must open with a report" {
    try requireReportFirst(&empty_report);

    try std.testing.expectError(error.ZixWebrtc_MediaRtcp_NotAReport, requireReportFirst(&sdes));
    try std.testing.expectError(
        error.ZixWebrtc_MediaRtcp_NotAReport,
        requireReportFirst(&[_]u8{}),
    );
}

test "zix webrtc media: rtcp requireReportFirst, reduced-size feedback is walked" {
    // RFC 5506 allows a lone feedback packet, so the walk accepts it and only the explicit check
    // says it does not open a compound the old way.
    const feedback =
        [_]u8{ 0x81, 205, 0x00, 0x02, 0xDE, 0xAD, 0xBE, 0xEF, 0x11, 0x22, 0x33, 0x44 };

    try validate(&feedback);
    try std.testing.expectEqual(@as(usize, 1), count(&feedback));
    try std.testing.expectError(
        error.ZixWebrtc_MediaRtcp_NotAReport,
        requireReportFirst(&feedback),
    );
}

test "zix webrtc media: rtcp writeHeader, a body that is not whole words is refused" {
    var buf: [8]u8 = undefined;

    try std.testing.expectError(
        error.ZixWebrtc_MediaRtcp_BadLength,
        writeHeader(&buf, .RR, 0, 3),
    );
    try std.testing.expectError(
        error.ZixWebrtc_MediaRtcp_NoSpace,
        writeHeader(buf[0..3], .RR, 0, 0),
    );
}

test "zix webrtc media: rtcp begin, padding belongs to the last packet" {
    // A receiver report followed by a padded SDES: the pad bytes are inside the SDES length, so
    // the walk lands exactly on the end without knowing anything about padding.
    var buf: [24]u8 = @splat(0);
    @memcpy(buf[0..8], &empty_report);
    @memcpy(buf[8..20], &sdes);

    buf[8] |= 0x20;
    std.mem.writeInt(u16, buf[10..12], 3, .big);
    buf[23] = 4;

    var walk = try begin(&buf);
    _ = walk.next();

    const padded = walk.next().?;

    try std.testing.expect(padded.has_padding);
    try std.testing.expectEqual(@as(usize, 16), padded.bytes.len);
    try std.testing.expect(walk.next() == null);
}

