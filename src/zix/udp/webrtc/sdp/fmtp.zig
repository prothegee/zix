//! ZIX Webrtc sdp fmtp
//!
//! ### file: src/zix/udp/webrtc/sdp/fmtp.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! SDP format parameters (RFC 8866 6.15).
//!
//! ### note:
//!
//! - The parameters are opaque here, and deliberately so. They are a codec's own language
//!   ("minptime=10;useinbandfec=1" means something to an Opus encoder and nothing to a
//!   forwarder), and zix has no encoder to hand them to.
//! - Opaque does not mean droppable. An answer that omits the parameters the offer carried tells
//!   the peer to fall back to defaults, which changes how it encodes. They are carried across
//!   unchanged for exactly that reason.
//! - This is the one attribute in the media set whose value legitimately contains semicolons.
//!   Nothing here splits on them.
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
const attribute = @import("attribute.zig");

// --------------------------------------------------------- //
// Public:

/// What `write` can raise.
pub const WriteError = error{
    /// The output buffer is too small.
    ZixWebrtc_SdpFmtp_NoSpace,
};

pub const Error = error{
    /// A payload type that is not a number, or one past 127.
    ZixWebrtc_SdpFmtp_BadPayloadType,
    /// Not a payload type, a space, and at least one parameter byte.
    ZixWebrtc_SdpFmtp_Malformed,
};

/// The attribute name this lives under.
pub const ATTRIBUTE: []const u8 = "fmtp";

/// One payload type's settings.
pub const Fmtp = @import("fmtp/Fmtp.zig");

/// Read an `a=fmtp` value.
///
/// Param:
/// value - []const u8 (everything after `fmtp:`, borrowed)
///
/// Return:
/// - Fmtp borrowing `value`
/// - Error.ZixWebrtc_SdpFmtp_Malformed, Error.ZixWebrtc_SdpFmtp_BadPayloadType
pub fn read(value: []const u8) Error!Fmtp {
    const space = std.mem.indexOfScalar(
        u8,
        value,
        ' ',
    ) orelse return Error.ZixWebrtc_SdpFmtp_Malformed;

    if (space == 0) return Error.ZixWebrtc_SdpFmtp_BadPayloadType;

    const parameters = value[space + 1 ..];

    if (parameters.len == 0) return Error.ZixWebrtc_SdpFmtp_Malformed;

    return .{
        .payload_type = std.fmt.parseInt(
            u7,
            value[0..space],
            10,
        ) catch |err| switch (err) {
            else => return Error.ZixWebrtc_SdpFmtp_BadPayloadType,
        },
        .parameters = parameters,
    };
}

/// The `a=fmtp` value for one payload type, out of a section.
///
/// Param:
/// section - []const u8 (a media section, borrowed)
/// payload_type - u7
///
/// Return:
/// - ?[]const u8, the value as written, borrowing `section`
pub fn findValue(section: []const u8, payload_type: u7) ?[]const u8 {
    var walk = attribute.Iterator.begin(section);

    while (walk.next()) |entry| {
        if (!std.mem.eql(u8, entry.name, ATTRIBUTE)) continue;

        const value = entry.value orelse continue;
        const parsed = read(value) catch |err| switch (err) {
            else => continue,
        };

        if (parsed.payload_type == payload_type) return value;
    }

    return null;
}

/// The settings for one payload type, out of a section.
///
/// Param:
/// section - []const u8
/// payload_type - u7
///
/// Return:
/// - ?Fmtp borrowing `section`
pub fn find(section: []const u8, payload_type: u7) ?Fmtp {
    const value = findValue(section, payload_type) orelse return null;

    return read(value) catch |err| switch (err) {
        else => null,
    };
}

/// How many bytes a value will take.
///
/// Param:
/// entry - Fmtp
///
/// Return:
/// - usize
pub fn valueLen(entry: Fmtp) usize {
    return 3 + 1 + entry.parameters.len;
}

/// Write an `a=fmtp` value.
///
/// Param:
/// out - []u8 (buffer to write into, from its start)
/// entry - Fmtp
///
/// Return:
/// - []const u8, the value alone, with no attribute name and no terminator
/// - Error.ZixWebrtc_SdpFmtp_NoSpace
pub fn write(out: []u8, entry: Fmtp) WriteError![]const u8 {
    var digits: [3]u8 = undefined;
    var count: usize = 0;
    var left: u8 = entry.payload_type;

    while (true) {
        digits[count] = '0' + (left % 10);
        count += 1;
        left /= 10;

        if (left == 0) break;
    }

    const total = count + 1 + entry.parameters.len;

    if (out.len < total) return WriteError.ZixWebrtc_SdpFmtp_NoSpace;

    for (0..count) |index| out[index] = digits[count - 1 - index];

    out[count] = ' ';
    @memcpy(out[count + 1 ..][0..entry.parameters.len], entry.parameters);

    return out[0..total];
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const audio_section: []const u8 =
    "m=audio 9 UDP/TLS/RTP/SAVPF 111 103\r\n" ++
    "a=rtpmap:111 opus/48000/2\r\n" ++
    "a=fmtp:111 minptime=10;useinbandfec=1\r\n" ++
    "a=rtpmap:103 ISAC/16000\r\n";

test "zix webrtc sdp: fmtp read, a parameter line reads into two fields" {
    const parsed = try read("111 minptime=10;useinbandfec=1");

    try std.testing.expectEqual(@as(u7, 111), parsed.payload_type);
    try std.testing.expectEqualStrings("minptime=10;useinbandfec=1", parsed.parameters);
}

test "zix webrtc sdp: fmtp read, the parameters keep their semicolons and spaces" {
    // A codec's own language. Splitting it here would be inventing structure that the next
    // codec does not have.
    const parsed = try read("96 profile-level-id=42e01f;packetization-mode=1");

    try std.testing.expectEqualStrings(
        "profile-level-id=42e01f;packetization-mode=1",
        parsed.parameters,
    );

    const spaced = try read("97 apt=96; x=1");
    try std.testing.expectEqualStrings("apt=96; x=1", spaced.parameters);
}

test "zix webrtc sdp: fmtp read, a malformed value is refused" {
    try std.testing.expectError(error.ZixWebrtc_SdpFmtp_Malformed, read("111"));
    try std.testing.expectError(error.ZixWebrtc_SdpFmtp_Malformed, read("111 "));
    try std.testing.expectError(error.ZixWebrtc_SdpFmtp_Malformed, read(""));
}

test "zix webrtc sdp: fmtp read, a bad payload type is refused" {
    try std.testing.expectError(error.ZixWebrtc_SdpFmtp_BadPayloadType, read(" minptime=10"));
    try std.testing.expectError(error.ZixWebrtc_SdpFmtp_BadPayloadType, read("x minptime=10"));
    try std.testing.expectError(error.ZixWebrtc_SdpFmtp_BadPayloadType, read("128 minptime=10"));
}

test "zix webrtc sdp: fmtp find, a section is searched by payload type" {
    try std.testing.expectEqualStrings(
        "minptime=10;useinbandfec=1",
        find(audio_section, 111).?.parameters,
    );
    try std.testing.expect(find(audio_section, 103) == null);
    try std.testing.expect(findValue(audio_section, 103) == null);
}

test "zix webrtc sdp: fmtp find, a malformed line is passed over rather than fatal" {
    const ragged: []const u8 =
        "m=audio 9 UDP/TLS/RTP/SAVPF 111\r\n" ++
        "a=fmtp:broken\r\n" ++
        "a=fmtp:111 minptime=10\r\n";

    try std.testing.expectEqualStrings("minptime=10", find(ragged, 111).?.parameters);
}

test "zix webrtc sdp: fmtp write, what was written reads back the same" {
    var buf: [64]u8 = undefined;
    const written = try write(&buf, .{
        .payload_type = 111,
        .parameters = "minptime=10;useinbandfec=1",
    });

    try std.testing.expectEqualStrings("111 minptime=10;useinbandfec=1", written);
    try std.testing.expectEqual(@as(u7, 111), (try read(written)).payload_type);
}

test "zix webrtc sdp: fmtp write, a one-digit payload type writes one digit" {
    var buf: [32]u8 = undefined;
    const written = try write(&buf, .{
        .payload_type = 0,
        .parameters = "x=1",
    });

    try std.testing.expectEqualStrings("0 x=1", written);
}

test "zix webrtc sdp: fmtp write, a short buffer errors" {
    var buf: [4]u8 = undefined;

    try std.testing.expectError(error.ZixWebrtc_SdpFmtp_NoSpace, write(&buf, .{
        .payload_type = 111,
        .parameters = "minptime=10",
    }));
}

test "zix webrtc sdp: fmtp, offered parameters survive a round trip unchanged" {
    // Dropping them would silently tell the peer to fall back to its defaults.
    var buf: [64]u8 = undefined;
    const offered = findValue(audio_section, 111).?;
    const written = try write(&buf, try read(offered));

    try std.testing.expectEqualStrings(offered, written);
}

