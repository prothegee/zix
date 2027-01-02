//! ZIX Webrtc ice check role
//!
//! ### file: src/zix/udp/webrtc/ice/check/role.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Which agent nominates. Exactly one of a pair holds each role (RFC 8445 6.1.1), and a lite
//! agent is always the controlled one.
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
const Request = @import("Request.zig");
const check_mod = @import("../check.zig");
const message = @import("../../stun/message.zig");

// --------------------------------------------------------- //
// Public:

/// Which agent nominates. Exactly one of a pair holds each role (RFC 8445 6.1.1), and a lite
/// agent is always the controlled one.
pub const Role = enum { CONTROLLING, CONTROLLED };

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const TEST_TRANSACTION_ID: [message.TRANSACTION_ID_LEN]u8 = .{
    0xB7,
    0xE7,
    0xA7,
    0x01,
    0xBC,
    0x34,
    0xD6,
    0x86,
    0xFA,
    0x87,
    0xDF,
    0xAE,
};
const TEST_PASSWORD: []const u8 = "asd88fgpdd777uzjYhagZg";
const TEST_TIEBREAKER: u64 = 0x932FF9B151263B36;

fn testRequest(use_candidate: bool) Request {
    return .{
        .transaction_id = TEST_TRANSACTION_ID,
        .username = "8hhY:9uB6",
        .password = TEST_PASSWORD,
        .priority = 1845494271,
        .role = .CONTROLLING,
        .tiebreaker = TEST_TIEBREAKER,
        .use_candidate = use_candidate,
    };
}

test "zix webrtc ice: check write, a built check reads back field for field" {
    var buf: [256]u8 = undefined;
    const datagram = try check_mod.writeRequest(&buf, testRequest(false));

    const request = try message.parse(datagram);
    try std.testing.expectEqual(message.Class.REQUEST, request.class);
    try std.testing.expectEqual(message.Method.BINDING, request.method);

    const check = try check_mod.read(request);
    try std.testing.expectEqualStrings("8hhY:9uB6", check.username.?);
    try std.testing.expectEqual(@as(u32, 1845494271), check.priority.?);
    try std.testing.expectEqual(Role.CONTROLLING, check.role.?);
    try std.testing.expectEqual(TEST_TIEBREAKER, check.tiebreaker);
    try std.testing.expect(!check.use_candidate);
    try std.testing.expect(check.has_integrity);
}

test "zix webrtc ice: check write, the controlled role picks the other attribute type" {
    var params = testRequest(false);
    params.role = .CONTROLLED;

    var buf: [256]u8 = undefined;
    const request = try message.parse(try check_mod.writeRequest(&buf, params));

    try std.testing.expect(request.find(.ICE_CONTROLLED) != null);
    try std.testing.expectEqual(@as(?message.Attribute, null), request.find(.ICE_CONTROLLING));

    const check = try check_mod.read(request);
    try std.testing.expectEqual(Role.CONTROLLED, check.role.?);
    try std.testing.expectEqual(TEST_TIEBREAKER, check.tiebreaker);
}

test "zix webrtc ice: check read, a request with no ice attributes reads as empty" {
    var buf: [64]u8 = undefined;
    var writer = try message.Writer.init(&buf, .REQUEST, .BINDING, TEST_TRANSACTION_ID);

    const check = try check_mod.read(try message.parse(writer.finish()));
    try std.testing.expectEqual(@as(?[]const u8, null), check.username);
    try std.testing.expectEqual(@as(?u32, null), check.priority);
    try std.testing.expectEqual(@as(?Role, null), check.role);
    try std.testing.expectEqual(@as(u64, 0), check.tiebreaker);
    try std.testing.expect(!check.use_candidate);
    try std.testing.expect(!check.has_integrity);
}

