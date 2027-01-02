//! ZIX Webrtc sctp parameter
//!
//! ### file: src/zix/udp/webrtc/sctp/parameter.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! SCTP variable-length parameters (RFC 9260 3.2.1).
//!
//! ### note:
//!
//! - A parameter type and a chunk type are different numbering spaces, so they are different
//!   files. What they share is the 4-byte alignment rule, which is a property of the wire format
//!   rather than of either registry.
//! - Parameter types are unique across all chunks (RFC 9260 3.2.1). Type 5 means an IPv4 address
//!   wherever it appears, so one registry covers every chunk that carries parameters.
//! - The top two bits of the type say what to do with a parameter this endpoint does not know,
//!   the same trick chunk types use, but the actions are scoped to the chunk being parsed rather
//!   than to the whole packet.
//! - Under DTLS there are no address parameters to send: RFC 8261 6.1 forbids IPv4 Address, IPv6
//!   Address, and Supported Address Types, because SCTP over DTLS is always single-homed. They
//!   stay in the registry so an arriving one is recognised and ignored rather than reported.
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
    /// A parameter length below the header size, which cannot be right at any type.
    ZixWebrtc_SctpParameter_BadLength,
    /// The region has no room for another parameter.
    ZixWebrtc_SctpParameter_NoSpace,
    /// A parameter claims to run past the end of the region.
    ZixWebrtc_SctpParameter_Truncated,
};

/// Type and length.
pub const HEADER_LEN: usize = 4;

/// Every parameter starts on a 4-byte boundary (RFC 9260 3.2.1).
pub const ALIGNMENT: usize = 4;

/// Largest value the length field can hold.
pub const MAX_PARAMETER_LEN: usize = std.math.maxInt(u16);

/// One parameter, borrowed from the region it was read out of.
pub const Parameter = @import("parameter/Parameter.zig");

/// Walks the parameters of a validated region.
pub const Iterator = @import("parameter/Iterator.zig");

/// Parameter types this build knows.
pub const Type = @import("parameter/type.zig").Type;

/// What an endpoint does with a parameter type it does not recognise (RFC 9260 3.2.1 Table 3).
pub const UnknownAction = @import("parameter/unknown_action.zig").UnknownAction;

/// Size a parameter of `len` bytes occupies once padded to the next 4-byte boundary.
///
/// Param:
/// len - usize (parameter length as the length field states it, header included)
///
/// Return:
/// - usize
pub fn paddedLen(len: usize) usize {
    return std.mem.alignForward(usize, len, ALIGNMENT);
}

/// The handling rule carried in the top two bits of the type number.
///
/// Param:
/// kind - Type
///
/// Return:
/// - UnknownAction
pub fn unknownAction(kind: Type) UnknownAction {
    return switch (@backingInt(kind) >> 14) {
        0 => .STOP,
        1 => .STOP_AND_REPORT,
        2 => .SKIP,
        else => .SKIP_AND_REPORT,
    };
}

/// Whether this build decodes the parameter type.
///
/// Param:
/// kind - Type
///
/// Return:
/// - bool
pub fn isKnown(kind: Type) bool {
    return switch (kind) {
        .HEARTBEAT_INFO,
        .IPV4_ADDRESS,
        .IPV6_ADDRESS,
        .STATE_COOKIE,
        .UNRECOGNIZED_PARAMETER,
        .COOKIE_PRESERVATIVE,
        .HOST_NAME_ADDRESS,
        .SUPPORTED_ADDRESS_TYPES,
        .OUTGOING_SSN_RESET,
        .INCOMING_SSN_RESET,
        .SSN_TSN_RESET,
        .RECONFIG_RESPONSE,
        .ADD_OUTGOING_STREAMS,
        .ADD_INCOMING_STREAMS,
        .SUPPORTED_EXTENSIONS,
        .FORWARD_TSN_SUPPORTED,
        => true,
        else => false,
    };
}

/// Check that every parameter in a region is framed correctly.
///
/// Note:
/// - Call this once before iterating. `Iterator` trusts the region afterwards.
/// - The last parameter of a chunk may end without its padding (RFC 9260 3.2).
///
/// Param:
/// region - []const u8 (the part of a chunk value that holds parameters)
///
/// Return:
/// - void
/// - Error.ZixWebrtc_SctpParameter_BadLength if a parameter claims a length below the header
///   size
/// - Error.ZixWebrtc_SctpParameter_Truncated if a parameter runs past the end of the region
pub fn validate(region: []const u8) Error!void {
    var pos: usize = 0;

    while (pos < region.len) {
        if (region.len - pos < HEADER_LEN) return Error.ZixWebrtc_SctpParameter_Truncated;

        const len = std.mem.readInt(u16, region[pos + 2 ..][0..2], .big);

        if (len < HEADER_LEN) return Error.ZixWebrtc_SctpParameter_BadLength;
        if (region.len - pos < len) return Error.ZixWebrtc_SctpParameter_Truncated;

        const advance = paddedLen(len);

        pos += if (region.len - pos < advance) region.len - pos else advance;
    }
}

/// First parameter of a given type in a validated region.
///
/// Param:
/// region - []const u8 (validated parameter region)
/// kind - Type
///
/// Return:
/// - ?Parameter
pub fn find(region: []const u8, kind: Type) ?Parameter {
    var iterator = Iterator{ .region = region };

    while (iterator.next()) |item| {
        if (item.kind == kind) return item;
    }

    return null;
}

/// How much of a region a receiver is allowed to read.
///
/// Note:
/// - An unknown parameter whose type says STOP cancels every parameter after it (RFC 9260
///   3.2.1). What was already read stays read, so this is a prefix length rather than an error.
/// - Every parameter this build cares about sits in the skip range, so under DTLS this returns
///   the whole region in practice. It matters when a peer sends something from the stop range
///   ahead of the state cookie, where using the cookie anyway would be wrong.
///
/// Param:
/// region - []const u8 (validated parameter region)
///
/// Return:
/// - usize, the length of the prefix that may be read
pub fn readableLen(region: []const u8) usize {
    var iterator = Iterator{ .region = region };

    while (iterator.next()) |item| {
        if (isKnown(item.kind)) continue;

        switch (unknownAction(item.kind)) {
            .STOP, .STOP_AND_REPORT => return item.offset,
            .SKIP, .SKIP_AND_REPORT => continue,
        }
    }

    return region.len;
}

/// Unknown parameters whose type asks to be reported back to the sender.
///
/// Note:
/// - Scanning stops after a parameter from the stop range, matching `readableLen`.
/// - Repeats are not merged. Each report echoes a whole parameter, so two of the same type are
///   two distinct things to hand back.
///
/// Param:
/// region - []const u8 (validated parameter region)
/// out - []Parameter (caller storage, the scan stops when it is full)
///
/// Return:
/// - []Parameter, a prefix of `out`
pub fn collectReportable(region: []const u8, out: []Parameter) []Parameter {
    var count: usize = 0;

    var iterator = Iterator{ .region = region };
    while (iterator.next()) |item| {
        if (isKnown(item.kind)) continue;

        const action = unknownAction(item.kind);
        const report = action == .STOP_AND_REPORT or action == .SKIP_AND_REPORT;

        if (report and count < out.len) {
            out[count] = item;
            count += 1;
        }

        if (action == .STOP or action == .STOP_AND_REPORT) break;
    }

    return out[0..count];
}

/// Write one whole parameter, header then value then padding.
///
/// Param:
/// out - []u8 (buffer to write into, from its start)
/// kind - Type
/// value - []const u8 (parameter body, padding excluded)
///
/// Return:
/// - []const u8 covering header, value, and padding
/// - Error.ZixWebrtc_SctpParameter_NoSpace if the buffer cannot hold the padded parameter
/// - Error.ZixWebrtc_SctpParameter_BadLength if the value is too long for the 16-bit length
///   field
pub fn write(out: []u8, kind: Type, value: []const u8) Error![]const u8 {
    const len = HEADER_LEN + value.len;

    if (len > MAX_PARAMETER_LEN) return Error.ZixWebrtc_SctpParameter_BadLength;

    const total = paddedLen(len);

    if (out.len < total) return Error.ZixWebrtc_SctpParameter_NoSpace;

    std.mem.writeInt(u16, out[0..2], @backingInt(kind), .big);
    std.mem.writeInt(u16, out[2..4], @intCast(len), .big);
    @memcpy(out[HEADER_LEN..][0..value.len], value);
    @memset(out[len..total], 0);

    return out[0..total];
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: parameter registry, the known types decode" {
    try std.testing.expect(isKnown(.STATE_COOKIE));
    try std.testing.expect(isKnown(.FORWARD_TSN_SUPPORTED));
    try std.testing.expect(isKnown(.OUTGOING_SSN_RESET));
    try std.testing.expect(!isKnown(@fromBackingInt(@intCast(0x0003))));
    try std.testing.expect(!isKnown(@fromBackingInt(@intCast(0xC001))));
}

test "zix webrtc sctp: parameter write, an unaligned value is zero padded" {
    var buf: [16]u8 = undefined;
    const written = try write(&buf, .HEARTBEAT_INFO, "xyz");

    try std.testing.expectEqual(@as(usize, 8), written.len);
    try std.testing.expectEqual(@as(u16, 7), std.mem.readInt(u16, written[2..4], .big));
    try std.testing.expectEqual(@as(u8, 0), written[7]);
}

test "zix webrtc sctp: parameter write, an empty value gives a bare header" {
    var buf: [8]u8 = undefined;
    const written = try write(&buf, .FORWARD_TSN_SUPPORTED, &.{});

    try std.testing.expectEqualSlices(u8, &.{ 0xC0, 0x00, 0x00, 0x04 }, written);
}

test "zix webrtc sctp: parameter write, a buffer too small errors" {
    var buf: [4]u8 = undefined;

    try std.testing.expectError(
        error.ZixWebrtc_SctpParameter_NoSpace,
        write(&buf, .STATE_COOKIE, "abcd"),
    );
}

test "zix webrtc sctp: parameter find, the right type is picked out of a mixed region" {
    var buf: [64]u8 = undefined;
    var pos: usize = 0;

    pos += (try write(buf[pos..], .FORWARD_TSN_SUPPORTED, &.{})).len;
    pos += (try write(buf[pos..], .STATE_COOKIE, "the-cookie")).len;
    pos += (try write(buf[pos..], .SUPPORTED_EXTENSIONS, &.{ 130, 192 })).len;

    const region = buf[0..pos];
    try validate(region);

    try std.testing.expectEqualStrings("the-cookie", find(region, .STATE_COOKIE).?.value);
    try std.testing.expectEqual(@as(usize, 0), find(region, .FORWARD_TSN_SUPPORTED).?.value.len);
    try std.testing.expectEqualSlices(
        u8,
        &.{ 130, 192 },
        find(region, .SUPPORTED_EXTENSIONS).?.value,
    );
    try std.testing.expect(find(region, .IPV4_ADDRESS) == null);
}

test "zix webrtc sctp: parameter find, the first of a repeated type is returned" {
    var buf: [32]u8 = undefined;
    var pos: usize = 0;

    pos += (try write(buf[pos..], .HEARTBEAT_INFO, "aaaa")).len;
    pos += (try write(buf[pos..], .HEARTBEAT_INFO, "bbbb")).len;

    const region = buf[0..pos];
    try validate(region);

    try std.testing.expectEqualStrings("aaaa", find(region, .HEARTBEAT_INFO).?.value);
}

test "zix webrtc sctp: parameter validate, a length below the header size errors" {
    const region: [4]u8 = .{ 0x00, 0x07, 0x00, 0x02 };

    try std.testing.expectError(error.ZixWebrtc_SctpParameter_BadLength, validate(&region));
}

test "zix webrtc sctp: parameter validate, a parameter running past the region errors" {
    const region: [4]u8 = .{ 0x00, 0x07, 0x00, 0x10 };

    try std.testing.expectError(error.ZixWebrtc_SctpParameter_Truncated, validate(&region));
}

test "zix webrtc sctp: parameter validate, an empty region is accepted" {
    try validate(&.{});
    try std.testing.expect(find(&.{}, .STATE_COOKIE) == null);
}

test "zix webrtc sctp: parameter readable, a region of known types is readable whole" {
    var buf: [32]u8 = undefined;
    var pos: usize = 0;

    pos += (try write(buf[pos..], .FORWARD_TSN_SUPPORTED, &.{})).len;
    pos += (try write(buf[pos..], .STATE_COOKIE, "abcd")).len;

    const region = buf[0..pos];
    try validate(region);

    try std.testing.expectEqual(pos, readableLen(region));
}

test "zix webrtc sctp: parameter readable, an unknown type from the stop range cuts it short" {
    var buf: [48]u8 = undefined;
    var pos: usize = 0;

    pos += (try write(buf[pos..], .FORWARD_TSN_SUPPORTED, &.{})).len;
    const stop_at = pos;
    pos += (try write(buf[pos..], @fromBackingInt(@intCast(0x0003)), "no")).len;
    pos += (try write(buf[pos..], .STATE_COOKIE, "abcd")).len;

    const region = buf[0..pos];
    try validate(region);

    // The cookie is past the stop, so a receiver must not use it even though `find` sees it.
    try std.testing.expectEqual(stop_at, readableLen(region));
    try std.testing.expect(find(region[0..readableLen(region)], .STATE_COOKIE) == null);
}

test "zix webrtc sctp: parameter readable, an unknown type from the skip range does not cut it" {
    var buf: [48]u8 = undefined;
    var pos: usize = 0;

    pos += (try write(buf[pos..], @fromBackingInt(@intCast(0x8003)), "skip")).len;
    pos += (try write(buf[pos..], .STATE_COOKIE, "abcd")).len;

    const region = buf[0..pos];
    try validate(region);

    try std.testing.expectEqual(pos, readableLen(region));
}

