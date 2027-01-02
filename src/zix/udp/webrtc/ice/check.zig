//! ZIX Webrtc ice check
//!
//! ### file: src/zix/udp/webrtc/ice/check.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! ICE connectivity check message (RFC 8445 7.1.1 / 7.3, attributes 16.1).
//!
//! ### note:
//!
//! - The attribute type numbers live in stun/message.zig with the rest of the registry, because
//!   an unknown-attribute scan has to recognise them. What they mean is here.
//! - A check is authenticated, always. USERNAME plus MESSAGE-INTEGRITY are not optional the way
//!   they are in plain STUN, so `writeRequest` takes a password and there is no way to build one
//!   without it.
//! - PRIORITY carries the priority the sender would give a peer-reflexive candidate discovered
//!   through this check (RFC 8445 7.1.1), not the priority of the candidate it is sending from.
//!   A responder that is not doing candidate discovery reads it and does nothing with it.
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
const credentials = @import("credentials.zig");
const message = @import("../stun/message.zig");

// --------------------------------------------------------- //
// Private:

/// Map a Writer error onto the same condition of this module.
fn writerError(err: message.Writer.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_StunMessageWriter_NoSpace => Error.ZixWebrtc_IceCheck_NoSpace,
    };
}

/// Round a value length up to the 4-byte boundary every attribute ends on (RFC 8489 14).
fn padTo4(value_len: usize) usize {
    return (value_len + 3) & ~@as(usize, 3);
}

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// An attribute that runs past the message, or does not hold what its type needs.
    ZixWebrtc_IceCheck_BadAttribute,
    /// A buffer handed in is too small for what had to go in it.
    ZixWebrtc_IceCheck_NoSpace,
};

/// Size of the ICE-CONTROLLING and ICE-CONTROLLED values, a 64-bit tiebreaker (RFC 8445 16.1).
pub const TIEBREAKER_LEN: usize = 8;

/// Size of the PRIORITY value (RFC 8445 16.1).
pub const PRIORITY_LEN: usize = 4;

/// What a responder needs out of a connectivity check.
pub const Check = @import("check/Check.zig");

/// Everything a connectivity check carries.
pub const Request = @import("check/Request.zig");

/// Which agent nominates. Exactly one of a pair holds each role (RFC 8445 6.1.1), and a lite
/// agent is always the controlled one.
pub const Role = @import("check/role.zig").Role;

/// Read the ICE fields out of a parsed binding request.
///
/// Note:
/// - An attribute of the wrong length is an error rather than a silently dropped field. Reading
///   a malformed ICE-CONTROLLED as "no role" would skip the role conflict check, which is the
///   one place a badly formed check has to change what the responder answers.
///
/// Param:
/// request - stun.message.Message (an already parsed request)
///
/// Return:
/// - Check (borrowing the request bytes)
/// - Error.ZixWebrtc_IceCheck_BadAttribute when a value length does not match its type, or both
///   role attributes are present at once
pub fn read(request: message.Message) Error!Check {
    var check: Check = .{};

    if (request.find(.USERNAME)) |attr| check.username = attr.value;
    if (request.find(.MESSAGE_INTEGRITY)) |_| check.has_integrity = true;

    if (request.find(.PRIORITY)) |attr| {
        if (attr.value.len != PRIORITY_LEN) return Error.ZixWebrtc_IceCheck_BadAttribute;

        check.priority = std.mem.readInt(u32, attr.value[0..4], .big);
    }

    if (request.find(.USE_CANDIDATE)) |attr| {
        if (attr.value.len != 0) return Error.ZixWebrtc_IceCheck_BadAttribute;

        check.use_candidate = true;
    }

    const controlling = request.find(.ICE_CONTROLLING);
    const controlled = request.find(.ICE_CONTROLLED);

    if (controlling != null and controlled != null) return Error.ZixWebrtc_IceCheck_BadAttribute;

    if (controlling orelse controlled) |attr| {
        if (attr.value.len != TIEBREAKER_LEN) return Error.ZixWebrtc_IceCheck_BadAttribute;

        check.role = if (controlling != null) .CONTROLLING else .CONTROLLED;
        check.tiebreaker = std.mem.readInt(u64, attr.value[0..8], .big);
    }

    return check;
}

/// Build a connectivity check (RFC 8445 7.1.1).
///
/// Note:
/// - MESSAGE-INTEGRITY and FINGERPRINT are appended last and in that order, which is the only
///   order in which both can be verified.
///
/// Param:
/// out - []u8 (destination, size it with requestLen)
/// request - Request
///
/// Return:
/// - []const u8 (the check, borrowing out)
/// - Error.ZixWebrtc_IceCheck_NoSpace when out is too small
pub fn writeRequest(out: []u8, request: Request) Error![]const u8 {
    var writer = message.Writer.init(
        out,
        .REQUEST,
        .BINDING,
        request.transaction_id,
    ) catch |err| return writerError(err);

    writer.addAttribute(.USERNAME, request.username) catch |err| return writerError(err);
    try addPriority(&writer, request.priority);
    try addRole(&writer, request.role, request.tiebreaker);

    if (request.use_candidate) try addUseCandidate(&writer);

    writer.addMessageIntegrity(request.password) catch |err| return writerError(err);
    writer.addFingerprint() catch |err| return writerError(err);

    return writer.finish();
}

/// Bytes a check occupies on the wire, so a caller can size one buffer and stop guessing.
pub fn requestLen(username_len: usize, use_candidate: bool) usize {
    const username_bytes = message.ATTRIBUTE_HEADER_LEN + padTo4(username_len);
    const use_candidate_bytes: usize = if (use_candidate) message.ATTRIBUTE_HEADER_LEN else 0;

    return message.HEADER_LEN + username_bytes +
        (message.ATTRIBUTE_HEADER_LEN + PRIORITY_LEN) +
        (message.ATTRIBUTE_HEADER_LEN + TIEBREAKER_LEN) +
        use_candidate_bytes + message.MESSAGE_INTEGRITY_LEN + message.FINGERPRINT_LEN;
}

/// Append PRIORITY (RFC 8445 16.1).
pub fn addPriority(writer: *message.Writer, priority: u32) Error!void {
    var value: [PRIORITY_LEN]u8 = undefined;
    std.mem.writeInt(u32, &value, priority, .big);

    writer.addAttribute(.PRIORITY, &value) catch |err| return writerError(err);
}

/// Append USE-CANDIDATE (RFC 8445 16.1), the flag that nominates a pair. It carries no value,
/// its presence is the whole signal.
pub fn addUseCandidate(writer: *message.Writer) Error!void {
    writer.addAttribute(.USE_CANDIDATE, "") catch |err| return writerError(err);
}

/// Append ICE-CONTROLLING or ICE-CONTROLLED with the sender's tiebreaker (RFC 8445 16.1).
///
/// Note:
/// - The tiebreaker has to stay the same for the whole session, including across a role switch.
///   Regenerating it per check makes a role conflict unresolvable, because each side keeps
///   comparing against a number the other has already replaced.
pub fn addRole(writer: *message.Writer, role: Role, tiebreaker: u64) Error!void {
    var value: [TIEBREAKER_LEN]u8 = undefined;
    std.mem.writeInt(u64, &value, tiebreaker, .big);

    writer.addAttribute(switch (role) {
        .CONTROLLING => .ICE_CONTROLLING,
        .CONTROLLED => .ICE_CONTROLLED,
    }, &value) catch |err| return writerError(err);
}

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

test "zix webrtc ice: check write, both credentials attributes verify on the built check" {
    var buf: [256]u8 = undefined;
    const request = try message.parse(try writeRequest(&buf, testRequest(false)));

    try std.testing.expectEqual(
        message.IntegrityState.VALID,
        request.messageIntegrity(TEST_PASSWORD),
    );
    try std.testing.expectEqual(message.FingerprintState.VALID, request.fingerprint());

    // FINGERPRINT is last, which is what lets the integrity attribute before it still verify.
    try std.testing.expectEqual(
        (try writeRequest(&buf, testRequest(false))).len,
        request.find(.FINGERPRINT).?.offset + message.FINGERPRINT_LEN,
    );
}

test "zix webrtc ice: check write, use-candidate is a flag and carries no value" {
    var buf: [256]u8 = undefined;
    const request = try message.parse(try writeRequest(&buf, testRequest(true)));

    const attr = request.find(.USE_CANDIDATE).?;
    try std.testing.expectEqual(@as(usize, 0), attr.value.len);

    const check = try read(request);
    try std.testing.expect(check.use_candidate);
}

test "zix webrtc ice: check length, the published size matches the bytes written" {
    var buf: [256]u8 = undefined;

    const plain = try writeRequest(&buf, testRequest(false));
    try std.testing.expectEqual(plain.len, requestLen("8hhY:9uB6".len, false));

    const nominating = try writeRequest(&buf, testRequest(true));
    try std.testing.expectEqual(nominating.len, requestLen("8hhY:9uB6".len, true));

    // A buffer of exactly that size works, one byte less does not.
    var exact: [requestLen("8hhY:9uB6".len, false)]u8 = undefined;
    _ = try writeRequest(&exact, testRequest(false));

    var one_short: [requestLen("8hhY:9uB6".len, false) - 1]u8 = undefined;
    try std.testing.expectError(
        error.ZixWebrtc_IceCheck_NoSpace,
        writeRequest(&one_short, testRequest(false)),
    );
}

test "zix webrtc ice: check read, an attribute of the wrong length is an error" {
    const cases = [_]struct { kind: message.AttributeType, value: []const u8 }{
        .{
            .kind = .PRIORITY,
            .value = "abc",
        },
        .{
            .kind = .PRIORITY,
            .value = "abcde",
        },
        .{
            .kind = .USE_CANDIDATE,
            .value = "x",
        },
        .{
            .kind = .ICE_CONTROLLING,
            .value = "seven!!",
        },
        .{
            .kind = .ICE_CONTROLLED,
            .value = "",
        },
    };

    for (cases) |case| {
        var buf: [64]u8 = undefined;
        var writer = try message.Writer.init(&buf, .REQUEST, .BINDING, TEST_TRANSACTION_ID);
        try writer.addAttribute(case.kind, case.value);

        try std.testing.expectError(
            error.ZixWebrtc_IceCheck_BadAttribute,
            read(try message.parse(writer.finish())),
        );
    }
}

test "zix webrtc ice: check read, claiming both roles at once is an error" {
    var buf: [128]u8 = undefined;
    var writer = try message.Writer.init(&buf, .REQUEST, .BINDING, TEST_TRANSACTION_ID);
    try addRole(&writer, .CONTROLLING, TEST_TIEBREAKER);
    try addRole(&writer, .CONTROLLED, TEST_TIEBREAKER);

    try std.testing.expectError(
        error.ZixWebrtc_IceCheck_BadAttribute,
        read(try message.parse(writer.finish())),
    );
}

test "zix webrtc ice: check read, integrity presence and validity are separate answers" {
    var buf: [256]u8 = undefined;
    const request = try message.parse(try writeRequest(&buf, testRequest(false)));

    const check = try read(request);
    try std.testing.expect(check.has_integrity);
    try std.testing.expectEqual(
        message.IntegrityState.INVALID,
        request.messageIntegrity("another password"),
    );
}

test "zix webrtc ice: check username, the built check splits into the two ufrags" {
    var username_buf: [credentials.MAX_USERNAME_LEN]u8 = undefined;
    const username = try credentials.writeUsername(&username_buf, "8hhY", "9uB6");

    var params = testRequest(false);
    params.username = username;

    var buf: [256]u8 = undefined;
    const check = try read(try message.parse(try writeRequest(&buf, params)));

    const parts = try credentials.splitUsername(check.username.?);
    try std.testing.expectEqualStrings("8hhY", parts.destination_ufrag);
    try std.testing.expectEqualStrings("9uB6", parts.source_ufrag);
}

