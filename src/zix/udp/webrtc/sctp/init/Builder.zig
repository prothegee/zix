//! ZIX Webrtc sctp init Builder
//!
//! ### file: src/zix/udp/webrtc/sctp/init/Builder.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Builds an INIT or INIT ACK body into a caller buffer.
//!
//! ### note:
//!
//! - Produces the chunk value. The caller decides whether it goes out as an INIT or an INIT ACK,
//!   and both must travel alone in their packet (RFC 9260 3).
//!
//! Usage:
//! ```zig
//! var buf: [256]u8 = undefined;
//! var builder = try init.Builder.begin(&buf, .{
//!     .initiate_tag = local_tag,
//!     .advertised_rwnd = 128 * 1024,
//!     .outbound_streams = 128,
//!     .inbound_streams = 128,
//!     .initial_tsn = local_tsn,
//! });
//! try builder.addForwardTsnSupported();
//! try builder.addSupportedExtensions(&.{ .RE_CONFIG, .FORWARD_TSN });
//! try builder.addStateCookie(cookie);
//!
//! try writer.addChunk(.INIT_ACK, 0, builder.chunkValue());
//! ```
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
const Fixed = @import("Fixed.zig");
const chunk = @import("../chunk.zig");
const init = @import("../init.zig");
const parameter = @import("../parameter.zig");

// --------------------------------------------------------- //
// Fields:

buf: []u8,
len: usize,

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// Map a parameter error onto the same condition of this module.
fn parameterError(err: parameter.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_SctpParameter_BadLength => Error.ZixWebrtc_SctpInitBuilder_BadLength,
        error.ZixWebrtc_SctpParameter_NoSpace => Error.ZixWebrtc_SctpInitBuilder_NoSpace,
        error.ZixWebrtc_SctpParameter_Truncated => Error.ZixWebrtc_SctpInitBuilder_Truncated,
    };
}

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// A parameter length below the parameter header size.
    ZixWebrtc_SctpInitBuilder_BadLength,
    /// The output buffer cannot hold what was asked for.
    ZixWebrtc_SctpInitBuilder_NoSpace,
    /// The advertised receive window is below 1500.
    ZixWebrtc_SctpInitBuilder_SmallWindow,
    /// Fewer bytes than the fixed fields need, or a parameter running past the end.
    ZixWebrtc_SctpInitBuilder_Truncated,
    /// The initiate tag is zero, which RFC 9260 3.3.2 forbids.
    ZixWebrtc_SctpInitBuilder_ZeroInitiateTag,
    /// Either stream count is zero, which RFC 9260 3.3.2 forbids.
    ZixWebrtc_SctpInitBuilder_ZeroStreams,
};

/// Write the fixed fields and start the parameter region.
///
/// Param:
/// buf - []u8 (output buffer)
/// fixed - Fixed
///
/// Return:
/// - Builder
/// - Error.ZixWebrtc_SctpInitBuilder_NoSpace if the buffer cannot hold the fixed fields
/// - Error.ZixWebrtc_SctpInitBuilder_ZeroInitiateTag,
///   Error.ZixWebrtc_SctpInitBuilder_SmallWindow, Error.ZixWebrtc_SctpInitBuilder_ZeroStreams if
///   the caller's own fields break the rules a receiver would reject them for
pub fn begin(buf: []u8, fixed: Fixed) Error!Self {
    if (buf.len < init.FIXED_LEN) return Error.ZixWebrtc_SctpInitBuilder_NoSpace;
    if (fixed.initiate_tag == 0) return Error.ZixWebrtc_SctpInitBuilder_ZeroInitiateTag;
    if (fixed.advertised_rwnd < init.MIN_ADVERTISED_RWND) {
        return Error.ZixWebrtc_SctpInitBuilder_SmallWindow;
    }
    if (fixed.outbound_streams == 0 or
        fixed.inbound_streams == 0) return Error.ZixWebrtc_SctpInitBuilder_ZeroStreams;

    std.mem.writeInt(u32, buf[0..4], fixed.initiate_tag, .big);
    std.mem.writeInt(u32, buf[4..8], fixed.advertised_rwnd, .big);
    std.mem.writeInt(u16, buf[8..10], fixed.outbound_streams, .big);
    std.mem.writeInt(u16, buf[10..12], fixed.inbound_streams, .big);
    std.mem.writeInt(u32, buf[12..16], fixed.initial_tsn, .big);

    return .{
        .buf = buf,
        .len = init.FIXED_LEN,
    };
}

/// Append a parameter of any type.
///
/// Param:
/// kind - parameter.Type
/// value - []const u8
///
/// Return:
/// - void
/// - Error.ZixWebrtc_SctpInitBuilder_NoSpace, Error.ZixWebrtc_SctpInitBuilder_BadLength
pub fn addParameter(self: *Self, kind: parameter.Type, value: []const u8) Error!void {
    const written = parameter.write(
        self.buf[self.len..],
        kind,
        value,
    ) catch |err| return parameterError(err);

    self.len += written.len;
}

/// Append the state cookie an INIT ACK hands out.
///
/// Param:
/// cookie - []const u8
///
/// Return:
/// - void
/// - Error.ZixWebrtc_SctpInitBuilder_NoSpace
pub fn addStateCookie(self: *Self, cookie: []const u8) Error!void {
    return self.addParameter(.STATE_COOKIE, cookie);
}

/// Announce partial reliability (RFC 3758 3.1). The parameter has no value.
///
/// Return:
/// - void
/// - Error.ZixWebrtc_SctpInitBuilder_NoSpace
pub fn addForwardTsnSupported(self: *Self) Error!void {
    return self.addParameter(.FORWARD_TSN_SUPPORTED, &.{});
}

/// Announce the chunk types this endpoint understands (RFC 5061 4.2.7).
///
/// Note:
/// - Listing RE_CONFIG here is what tells a peer it may close one data channel without
///   tearing down the association.
///
/// Param:
/// kinds - []const chunk.Type
///
/// Return:
/// - void
/// - Error.ZixWebrtc_SctpInitBuilder_NoSpace if the list is longer than MAX_SUPPORTED_EXTENSIONS
///   or does not fit
pub fn addSupportedExtensions(self: *Self, kinds: []const chunk.Type) Error!void {
    var list: [init.MAX_SUPPORTED_EXTENSIONS]u8 = undefined;

    if (kinds.len > list.len) return Error.ZixWebrtc_SctpInitBuilder_NoSpace;

    for (kinds, 0..) |kind, index| list[index] = @backingInt(kind);

    return self.addParameter(.SUPPORTED_EXTENSIONS, list[0..kinds.len]);
}

/// Report a parameter back to the sender, wrapped whole (RFC 9260 3.3.3.1.2).
///
/// Note:
/// - The inner parameter's padding lands exactly where the outer parameter's padding would,
///   because the outer header is itself 4 bytes. So the outer length counts the inner header
///   and value, and nothing else.
///
/// Param:
/// unknown - parameter.Parameter (as it arrived)
///
/// Return:
/// - void
/// - Error.ZixWebrtc_SctpInitBuilder_NoSpace, Error.ZixWebrtc_SctpInitBuilder_BadLength
pub fn addUnrecognized(self: *Self, unknown: parameter.Parameter) Error!void {
    const start = self.len;
    const inner_len = parameter.HEADER_LEN + unknown.value.len;

    if (self.buf.len -
        start < parameter.HEADER_LEN) return Error.ZixWebrtc_SctpInitBuilder_NoSpace;

    const inner = parameter.write(
        self.buf[start + parameter.HEADER_LEN ..],
        unknown.kind,
        unknown.value,
    ) catch |err| return parameterError(err);

    std.mem.writeInt(
        u16,
        self.buf[start..][0..2],
        @backingInt(parameter.Type.UNRECOGNIZED_PARAMETER),
        .big,
    );
    std.mem.writeInt(
        u16,
        self.buf[start + 2 ..][0..2],
        @intCast(parameter.HEADER_LEN + inner_len),
        .big,
    );

    self.len = start + parameter.HEADER_LEN + inner.len;
}

/// The finished chunk value.
///
/// Return:
/// - []const u8
pub fn chunkValue(self: Self) []const u8 {
    return self.buf[0..self.len];
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const sample_fixed: Fixed = .{
    .initiate_tag = 0x12345678,
    .advertised_rwnd = 128 * 1024,
    .outbound_streams = 128,
    .inbound_streams = 128,
    .initial_tsn = 0x0000ABCD,
};

test "zix webrtc sctp: init build, the fixed fields round trip" {
    var buf: [64]u8 = undefined;
    const builder = try Self.begin(&buf, sample_fixed);

    const parsed = try init.read(builder.chunkValue());

    try std.testing.expectEqual(sample_fixed, parsed.fixed);
    try std.testing.expectEqual(@as(usize, 0), parsed.parameters.len);
}

test "zix webrtc sctp: init build, an empty INIT body is exactly the fixed fields" {
    var buf: [64]u8 = undefined;
    const builder = try Self.begin(&buf, sample_fixed);

    try std.testing.expectEqual(init.FIXED_LEN, builder.chunkValue().len);
}

test "zix webrtc sctp: init build, the extension flags come back as the peer would read them" {
    var buf: [64]u8 = undefined;
    var builder = try Self.begin(&buf, sample_fixed);
    try builder.addForwardTsnSupported();
    try builder.addSupportedExtensions(&.{ .RE_CONFIG, .FORWARD_TSN });

    const parsed = try init.read(builder.chunkValue());

    try std.testing.expect(parsed.supportsForwardTsn());
    try std.testing.expect(parsed.supportsReconfig());
    try std.testing.expect(parsed.supportsChunk(.FORWARD_TSN));
    try std.testing.expect(!parsed.supportsChunk(.PAD));
}

test "zix webrtc sctp: init read, a body with no extension parameters announces nothing" {
    var buf: [64]u8 = undefined;
    const builder = try Self.begin(&buf, sample_fixed);

    const parsed = try init.read(builder.chunkValue());

    try std.testing.expect(!parsed.supportsForwardTsn());
    try std.testing.expect(!parsed.supportsReconfig());
    try std.testing.expect(parsed.stateCookie() == null);
}

test "zix webrtc sctp: init build, an INIT ACK carries the state cookie back out" {
    var buf: [128]u8 = undefined;
    var builder = try Self.begin(&buf, sample_fixed);
    try builder.addForwardTsnSupported();
    try builder.addStateCookie("a-signed-cookie");

    const parsed = try init.read(builder.chunkValue());

    try std.testing.expectEqualStrings("a-signed-cookie", parsed.stateCookie().?);
    try std.testing.expect(parsed.supportsForwardTsn());
}

test "zix webrtc sctp: init build, an unrecognised parameter is wrapped whole" {
    var buf: [128]u8 = undefined;
    var builder = try Self.begin(&buf, sample_fixed);
    try builder.addUnrecognized(.{
        .kind = @fromBackingInt(@intCast(0xC003)),
        .value = "odd",
        .offset = 0,
    });

    const parsed = try init.read(builder.chunkValue());
    const wrapper = parameter.find(parsed.readable(), .UNRECOGNIZED_PARAMETER).?;

    // The value is a whole parameter: type 0xC003, length 7, then the three bytes.
    try std.testing.expectEqual(@as(usize, 7), wrapper.value.len);
    try std.testing.expectEqual(
        @as(u16, 0xC003),
        std.mem.readInt(u16, wrapper.value[0..2], .big),
    );
    try std.testing.expectEqual(@as(u16, 7), std.mem.readInt(u16, wrapper.value[2..4], .big));
    try std.testing.expectEqualStrings("odd", wrapper.value[4..7]);
}

test "zix webrtc sctp: init read, an unknown parameter that asks to be reported is collected" {
    var buf: [128]u8 = undefined;
    var builder = try Self.begin(&buf, sample_fixed);
    try builder.addParameter(@fromBackingInt(@intCast(0xC003)), "report me");
    try builder.addForwardTsnSupported();

    const parsed = try init.read(builder.chunkValue());

    var found: [4]parameter.Parameter = undefined;
    const reportable = parsed.reportable(&found);

    try std.testing.expectEqual(@as(usize, 1), reportable.len);
    try std.testing.expectEqualStrings("report me", reportable[0].value);

    // Reporting it does not stop the flag after it from being read.
    try std.testing.expect(parsed.supportsForwardTsn());
}

test "zix webrtc sctp: init read, an unknown parameter from the stop range hides the rest" {
    var buf: [128]u8 = undefined;
    var builder = try Self.begin(&buf, sample_fixed);
    try builder.addParameter(@fromBackingInt(@intCast(0x0004)), "stop");
    try builder.addStateCookie("never used");

    const parsed = try init.read(builder.chunkValue());

    try std.testing.expect(parsed.stateCookie() == null);
}

test "zix webrtc sctp: init read, a zero initiate tag errors" {
    var buf: [64]u8 = undefined;
    const builder = try Self.begin(&buf, sample_fixed);
    const body = buf[0..builder.len];
    std.mem.writeInt(u32, body[0..4], 0, .big);

    try std.testing.expectError(error.ZixWebrtc_SctpInit_ZeroInitiateTag, init.read(body));
}

test "zix webrtc sctp: init read, a receive window under 1500 errors" {
    var buf: [64]u8 = undefined;
    const builder = try Self.begin(&buf, sample_fixed);
    const body = buf[0..builder.len];
    std.mem.writeInt(u32, body[4..8], 1499, .big);

    try std.testing.expectError(error.ZixWebrtc_SctpInit_SmallWindow, init.read(body));
}

test "zix webrtc sctp: init read, a window of exactly 1500 is accepted" {
    var buf: [64]u8 = undefined;
    var fixed = sample_fixed;
    fixed.advertised_rwnd = init.MIN_ADVERTISED_RWND;

    const builder = try Self.begin(&buf, fixed);
    const parsed = try init.read(builder.chunkValue());

    try std.testing.expectEqual(init.MIN_ADVERTISED_RWND, parsed.fixed.advertised_rwnd);
}

test "zix webrtc sctp: init read, a zero stream count errors on either side" {
    var buf: [64]u8 = undefined;
    const builder = try Self.begin(&buf, sample_fixed);
    const body = buf[0..builder.len];

    std.mem.writeInt(u16, body[8..10], 0, .big);
    try std.testing.expectError(error.ZixWebrtc_SctpInit_ZeroStreams, init.read(body));

    std.mem.writeInt(u16, body[8..10], 128, .big);
    std.mem.writeInt(u16, body[10..12], 0, .big);
    try std.testing.expectError(error.ZixWebrtc_SctpInit_ZeroStreams, init.read(body));
}

test "zix webrtc sctp: init build, the same rules are checked before writing" {
    var buf: [64]u8 = undefined;
    var fixed = sample_fixed;

    fixed.initiate_tag = 0;
    try std.testing.expectError(
        error.ZixWebrtc_SctpInitBuilder_ZeroInitiateTag,
        Self.begin(&buf, fixed),
    );

    fixed = sample_fixed;
    fixed.advertised_rwnd = 1000;
    try std.testing.expectError(
        error.ZixWebrtc_SctpInitBuilder_SmallWindow,
        Self.begin(&buf, fixed),
    );

    fixed = sample_fixed;
    fixed.outbound_streams = 0;
    try std.testing.expectError(
        error.ZixWebrtc_SctpInitBuilder_ZeroStreams,
        Self.begin(&buf, fixed),
    );
}

test "zix webrtc sctp: init build, a buffer too small for the fixed fields errors" {
    var buf: [15]u8 = undefined;

    try std.testing.expectError(
        error.ZixWebrtc_SctpInitBuilder_NoSpace,
        Self.begin(&buf, sample_fixed),
    );
}

test "zix webrtc sctp: init build, a parameter that does not fit errors" {
    var buf: [24]u8 = undefined;
    var builder = try Self.begin(&buf, sample_fixed);

    try std.testing.expectError(
        error.ZixWebrtc_SctpInitBuilder_NoSpace,
        builder.addStateCookie("this cookie is far too long"),
    );

    const parsed = try init.read(builder.chunkValue());
    try std.testing.expectEqual(sample_fixed.initiate_tag, parsed.fixed.initiate_tag);
}

test "zix webrtc sctp: init read, a parameter running past the body errors" {
    var buf: [24]u8 = undefined;
    var builder = try Self.begin(&buf, sample_fixed);
    try builder.addForwardTsnSupported();

    const body = buf[0..builder.len];
    std.mem.writeInt(u16, body[init.FIXED_LEN + 2 ..][0..2], 40, .big);

    try std.testing.expectError(error.ZixWebrtc_SctpInit_Truncated, init.read(body));
}

