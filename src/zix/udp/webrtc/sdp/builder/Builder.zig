//! ZIX Webrtc sdp builder Builder
//!
//! ### file: src/zix/udp/webrtc/sdp/builder/Builder.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Appends lines to one buffer, tracking how far along it is.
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
const attribute = @import("../attribute.zig");
const builder_mod = @import("../builder.zig");
const line = @import("../line.zig");
const session = @import("../session.zig");

// --------------------------------------------------------- //
// Fields:

out: []u8,
/// How many bytes have been written.
at: usize = 0,

const Self = @This();

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// The output buffer has no room left.
    ZixWebrtc_SdpBuilder_NoSpace,
};

/// Everything written so far.
///
/// Return:
/// - []const u8 borrowing the output buffer
pub fn written(self: *const Self) []const u8 {
    return self.out[0..self.at];
}

/// The room that is left.
///
/// Return:
/// - usize
pub fn remaining(self: *const Self) usize {
    return self.out.len - self.at;
}

/// Append one line of any type.
///
/// Param:
/// kind - line.Kind
/// value - []const u8 (everything after the equals sign)
///
/// Return:
/// - void
/// - Error.ZixWebrtc_SdpBuilder_NoSpace
pub fn addLine(self: *Self, kind: line.Kind, value: []const u8) Error!void {
    const wrote = line.write(
        self.out[self.at..],
        kind,
        value,
    ) catch |err| switch (err) {
        else => return Error.ZixWebrtc_SdpBuilder_NoSpace,
    };

    self.at += wrote.len;
}

/// Append one attribute line, in either the flag or the value form.
///
/// Param:
/// name - []const u8
/// value - ?[]const u8 (null for the flag form)
///
/// Return:
/// - void
/// - Error.ZixWebrtc_SdpBuilder_NoSpace
pub fn addAttribute(self: *Self, name: []const u8, value: ?[]const u8) Error!void {
    const wrote = attribute.write(
        self.out[self.at..],
        name,
        value,
    ) catch |err| switch (err) {
        else => return Error.ZixWebrtc_SdpBuilder_NoSpace,
    };

    self.at += wrote.len;
}

/// Append an attribute whose value is a number.
///
/// Param:
/// name - []const u8
/// value - u64
///
/// Return:
/// - void
/// - Error.ZixWebrtc_SdpBuilder_NoSpace
pub fn addNumber(self: *Self, name: []const u8, value: u64) Error!void {
    var digits: [builder_mod.MAX_DIGITS]u8 = undefined;

    try self.addAttribute(name, builder_mod.writeNumber(&digits, value));
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sdp: builder addLine, lines land one after another" {
    var buf: [128]u8 = undefined;
    var builder = Self{ .out = &buf };

    try builder.addLine(.VERSION, "0");
    try builder.addLine(.SESSION_NAME, "-");

    try std.testing.expectEqualStrings("v=0\r\ns=-\r\n", builder.written());
    try std.testing.expectEqual(@as(usize, 10), builder.at);
}

test "zix webrtc sdp: builder addAttribute, both attribute forms are written" {
    var buf: [128]u8 = undefined;
    var builder = Self{ .out = &buf };

    try builder.addAttribute("ice-lite", null);
    try builder.addAttribute("mid", "0");

    try std.testing.expectEqualStrings("a=ice-lite\r\na=mid:0\r\n", builder.written());
}

test "zix webrtc sdp: builder addNumber, a number is written in base ten" {
    var buf: [128]u8 = undefined;
    var builder = Self{ .out = &buf };

    try builder.addNumber("sctp-port", 5000);
    try builder.addNumber("max-message-size", 0);

    try std.testing.expectEqualStrings(
        "a=sctp-port:5000\r\na=max-message-size:0\r\n",
        builder.written(),
    );
}

test "zix webrtc sdp: builder, a full buffer errors rather than truncating" {
    // A truncated description parses as a valid shorter one, which is the whole reason this
    // reports instead of writing what fits.
    var buf: [6]u8 = undefined;
    var builder = Self{ .out = &buf };

    try builder.addLine(.VERSION, "0");

    try std.testing.expectError(
        error.ZixWebrtc_SdpBuilder_NoSpace,
        builder.addLine(.SESSION_NAME, "-"),
    );
    try std.testing.expectError(
        error.ZixWebrtc_SdpBuilder_NoSpace,
        builder.addAttribute("mid", "0"),
    );
    try std.testing.expectEqual(@as(usize, 5), builder.at);
}

test "zix webrtc sdp: builder remaining, it tracks what is left" {
    var buf: [32]u8 = undefined;
    var builder = Self{ .out = &buf };

    try std.testing.expectEqual(@as(usize, 32), builder.remaining());

    try builder.addLine(.VERSION, "0");

    try std.testing.expectEqual(@as(usize, 27), builder.remaining());
}

test "zix webrtc sdp: builder, two writers share one buffer without copying" {
    // The shape answer.zig and media_answer.zig use: one writes the session level, the other
    // picks up at the same offset and writes a section.
    var buf: [256]u8 = undefined;
    var builder = Self{ .out = &buf };

    try builder.addLine(.VERSION, "0");
    try builder.addLine(.ORIGIN, "- 1 1 IN IP4 0.0.0.0");
    try builder.addLine(.SESSION_NAME, "-");
    try builder.addLine(.TIME, "0 0");

    var section = Self{ .out = buf[builder.at..] };
    try section.addLine(.MEDIA, "audio 9 UDP/TLS/RTP/SAVPF 111");
    try section.addAttribute("mid", "0");

    builder.at += section.at;

    const parsed = try session.parse(builder.written());
    try std.testing.expectEqual(@as(usize, 1), parsed.sectionCount());
    try std.testing.expect(std.mem.endsWith(u8, builder.written(), "a=mid:0\r\n"));
}

