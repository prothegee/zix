//! ZIX fix admin
//!
//! ### file: src/zix/tcp/fix/admin.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Engine answers to session messages (Logon, Logout, Heartbeat, TestRequest),
//! the echo of an unrouted application message, and the idle heartbeat.
//!
//! ### note:
//!
//! Shared by serveConn and the ring, so both reply with the same bytes. Each
//! built reply takes the next MsgSeqNum of the session.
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
const wire = @import("wire.zig");
const msg_type = @import("msg_type.zig");
const parser = @import("parser.zig");
const builder = @import("builder.zig");
const Field = @import("Field.zig");
const BuildField = @import("BuildField.zig");
const Session = @import("Session.zig");
const Answer = @import("Answer.zig");
const Tag = @import("tag.zig").Tag;

// --------------------------------------------------------- //
// Private:

/// Text room of a u32 in decimal.
const U32_TEXT_LEN: usize = 10;

/// HeartBtInt used if the default cannot be rendered.
const FALLBACK_HEARTBEAT: []const u8 = "30";

/// Build one reply to the session peer and advance its sequence.
fn build(
    out: []u8,
    session: *Session,
    comp_id: []const u8,
    msgtype: []const u8,
    extra: []const BuildField,
) Error![]const u8 {
    const len = builder.buildMessage(
        out,
        comp_id,
        session.peer(),
        session.seq_out,
        msgtype,
        extra,
    ) catch |err| switch (err) {
        error.ZixFix_Builder_MessageTooLarge => return Error.ZixFix_Admin_MessageTooLarge,
    };
    session.seq_out +%= 1;

    return out[0..len];
}

/// Whether tag belongs to the standard header or trailer an echo rebuilds.
fn isEnvelope(tag: Tag) bool {
    return switch (tag) {
        .BeginString,
        .BodyLength,
        .MsgType,
        .SenderCompID,
        .TargetCompID,
        .MsgSeqNum,
        .SendingTime,
        .CheckSum,
        => true,
        else => false,
    };
}

fn logon(
    out: []u8,
    session: *Session,
    comp_id: []const u8,
    default_heartbeat_secs: u32,
    fields: []const Field,
) Error!Answer {
    const sender = parser.getField(fields, .SenderCompID) orelse "";
    if (!session.remember(sender)) return Error.ZixFix_Admin_CompIdTooLong;

    var default_buf: [U32_TEXT_LEN]u8 = undefined;
    const default_text = std.fmt.bufPrint(
        &default_buf,
        "{d}",
        .{default_heartbeat_secs},
    ) catch |err| switch (err) {
        error.NoSpaceLeft => FALLBACK_HEARTBEAT,
    };
    const extra = [_]BuildField{
        .{
            .tag = .EncryptMethod,
            .value = "0",
        },
        .{
            .tag = .HeartBtInt,
            .value = parser.getField(fields, .HeartBtInt) orelse default_text,
        },
    };

    return .{
        .bytes = try build(out, session, comp_id, msg_type.Logon, &extra),
        .label = "Logon",
    };
}

fn heartbeat(
    out: []u8,
    session: *Session,
    comp_id: []const u8,
    fields: []const Field,
) Error!Answer {
    var extra_buf: [1]BuildField = undefined;
    var extra_len: usize = 0;
    if (parser.getField(fields, .TestReqID)) |test_req_id| {
        extra_buf[0] = .{
            .tag = .TestReqID,
            .value = test_req_id,
        };
        extra_len = 1;
    }

    return .{
        .bytes = try build(out, session, comp_id, msg_type.Heartbeat, extra_buf[0..extra_len]),
        .label = "Heartbeat",
    };
}

fn testRequest(
    out: []u8,
    session: *Session,
    comp_id: []const u8,
    fields: []const Field,
) Error!Answer {
    const extra = [_]BuildField{
        .{
            .tag = .TestReqID,
            .value = parser.getField(fields, .TestReqID) orelse "0",
        },
    };

    return .{
        .bytes = try build(out, session, comp_id, msg_type.Heartbeat, &extra),
        .label = "TestRequest",
    };
}

/// Send the message back as itself, body fields only, under a fresh header.
fn echo(
    out: []u8,
    session: *Session,
    comp_id: []const u8,
    fields: []const Field,
    msgtype: []const u8,
) Error!Answer {
    var body: [wire.MAX_FIELDS]BuildField = undefined;
    var body_len: usize = 0;
    for (fields) |field| {
        if (isEnvelope(field.tag)) continue;
        if (body_len >= body.len) break;

        body[body_len] = .{
            .tag = field.tag,
            .value = field.value,
        };
        body_len += 1;
    }

    return .{
        .bytes = try build(out, session, comp_id, msgtype, body[0..body_len]),
        .label = "msg",
    };
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The Logon SenderCompID is longer than Session.MAX_COMP_ID
    ZixFix_Admin_CompIdTooLong,
    /// E.Q.: error.ZixFix_Builder_MessageTooLarge
    ZixFix_Admin_MessageTooLarge,
};

/// Whether msgtype is a session message the engine answers itself.
///
/// Param:
/// msgtype - []const u8 (tag 35 value)
///
/// Return:
/// - true for Logon, Logout, Heartbeat, and TestRequest
pub fn isAdmin(msgtype: []const u8) bool {
    return std.mem.eql(u8, msgtype, msg_type.Logon) or
        std.mem.eql(u8, msgtype, msg_type.Logout) or
        std.mem.eql(u8, msgtype, msg_type.Heartbeat) or
        std.mem.eql(u8, msgtype, msg_type.TestRequest);
}

/// The engine reply to one received message.
///
/// Note:
/// - Logon stores the peer CompID and echoes HeartBtInt, or the default.
/// - Logout answers with a Logout and closes.
/// - Heartbeat answers with a Heartbeat that keeps the TestReqID.
/// - TestRequest answers with a Heartbeat carrying its TestReqID.
/// - Any other message is echoed as itself without its header fields.
///
/// Param:
/// out - []u8 (reply buffer, wire.MAX_MSG_SIZE is always enough for a session reply)
/// session - *Session (sequence and peer of the connection)
/// comp_id - []const u8 (our SenderCompID)
/// default_heartbeat_secs - u32 (HeartBtInt when the Logon has none)
/// fields - []const Field (parsed fields of the message)
/// msgtype - []const u8 (its tag 35 value)
///
/// Return:
/// - Answer (bytes borrow out)
/// - Error.ZixFix_Admin_CompIdTooLong when a Logon CompID is too long
/// - Error.ZixFix_Admin_MessageTooLarge when the reply does not fit out
pub fn answer(
    out: []u8,
    session: *Session,
    comp_id: []const u8,
    default_heartbeat_secs: u32,
    fields: []const Field,
    msgtype: []const u8,
) Error!Answer {
    if (std.mem.eql(u8, msgtype, msg_type.Logon)) {
        return logon(out, session, comp_id, default_heartbeat_secs, fields);
    }

    if (std.mem.eql(u8, msgtype, msg_type.Logout)) {
        return .{
            .bytes = try build(out, session, comp_id, msg_type.Logout, &.{}),
            .close = true,
            .label = "Logout",
        };
    }

    if (std.mem.eql(u8, msgtype, msg_type.Heartbeat)) {
        return heartbeat(out, session, comp_id, fields);
    }

    if (std.mem.eql(u8, msgtype, msg_type.TestRequest)) {
        return testRequest(out, session, comp_id, fields);
    }

    return echo(out, session, comp_id, fields, msgtype);
}

/// The engine message after a silent heartbeat interval.
///
/// Note:
/// - First a TestRequest whose TestReqID is its own MsgSeqNum, then a Logout
///   that closes when the peer stays silent.
///
/// Param:
/// out - []u8 (reply buffer)
/// session - *Session (sequence, peer, and sent_test_request)
/// comp_id - []const u8 (our SenderCompID)
///
/// Return:
/// - Answer (bytes borrow out)
/// - Error.ZixFix_Admin_MessageTooLarge when the message does not fit out
pub fn idle(out: []u8, session: *Session, comp_id: []const u8) Error!Answer {
    if (session.sent_test_request) {
        return .{
            .bytes = try build(out, session, comp_id, msg_type.Logout, &.{}),
            .close = true,
            .label = "Logout",
        };
    }

    var id_buf: [U32_TEXT_LEN]u8 = undefined;
    const id = std.fmt.bufPrint(&id_buf, "{d}", .{session.seq_out}) catch |err| switch (err) {
        error.NoSpaceLeft => "1",
    };
    const extra = [_]BuildField{
        .{
            .tag = .TestReqID,
            .value = id,
        },
    };
    const bytes = try build(out, session, comp_id, msg_type.TestRequest, &extra);
    session.sent_test_request = true;

    return .{
        .bytes = bytes,
        .label = "TestRequest",
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const checksum = @import("checksum.zig");

/// Verify the checksum of bytes and parse its fields into out.
fn testParse(bytes: []const u8, out: *[wire.MAX_FIELDS]Field) ![]const Field {
    try std.testing.expect(checksum.verifyChecksum(bytes));

    return out[0..try parser.parseFields(bytes, out)];
}

/// Value of tag in the reply bytes.
fn testGet(bytes: []const u8, tag: Tag) !?[]const u8 {
    var fields: [wire.MAX_FIELDS]Field = undefined;

    return parser.getField(try testParse(bytes, &fields), tag);
}

fn testLoggedOn() Session {
    var session: Session = .{};
    _ = session.remember("CLIENT");

    return session;
}

test "zix fix: admin, isAdmin covers the four session messages" {
    try std.testing.expect(isAdmin(msg_type.Logon));
    try std.testing.expect(isAdmin(msg_type.Logout));
    try std.testing.expect(isAdmin(msg_type.Heartbeat));
    try std.testing.expect(isAdmin(msg_type.TestRequest));
}

test "zix fix: admin, isAdmin is false for application messages" {
    try std.testing.expect(!isAdmin(msg_type.NewOrderSingle));
    try std.testing.expect(!isAdmin(msg_type.Reject));
    try std.testing.expect(!isAdmin(""));
}

test "zix fix: admin, Logon reply swaps the CompIDs" {
    var out: [wire.MAX_MSG_SIZE]u8 = undefined;
    var session: Session = .{};
    const fields = [_]Field{
        .{
            .tag = .SenderCompID,
            .value = "CLIENT",
        },
        .{
            .tag = .HeartBtInt,
            .value = "15",
        },
    };

    const reply = try answer(&out, &session, "ZIX", 30, &fields, msg_type.Logon);
    
    try std.testing.expectEqualStrings("A", (try testGet(reply.bytes, .MsgType)).?);
    try std.testing.expectEqualStrings("ZIX", (try testGet(reply.bytes, .SenderCompID)).?);
    try std.testing.expectEqualStrings("CLIENT", (try testGet(reply.bytes, .TargetCompID)).?);
    try std.testing.expectEqualStrings("15", (try testGet(reply.bytes, .HeartBtInt)).?);
    try std.testing.expectEqualStrings("0", (try testGet(reply.bytes, .EncryptMethod)).?);
    try std.testing.expect(!reply.close);
    try std.testing.expectEqualStrings("Logon", reply.label);
    try std.testing.expectEqualStrings("CLIENT", session.peer());
}

test "zix fix: admin, Logon without HeartBtInt uses the default" {
    var out: [wire.MAX_MSG_SIZE]u8 = undefined;
    var session: Session = .{};
    const fields = [_]Field{
        .{
            .tag = .SenderCompID,
            .value = "CLIENT",
        },
    };

    const reply = try answer(&out, &session, "ZIX", 45, &fields, msg_type.Logon);

    try std.testing.expectEqualStrings("45", (try testGet(reply.bytes, .HeartBtInt)).?);
}

test "zix fix: admin, Logon with a CompID past the cap is CompIdTooLong" {
    var out: [wire.MAX_MSG_SIZE]u8 = undefined;
    var session: Session = .{};
    const long: [Session.MAX_COMP_ID + 1]u8 = @splat('c');
    const fields = [_]Field{
        .{
            .tag = .SenderCompID,
            .value = &long,
        },
    };

    try std.testing.expectError(
        Error.ZixFix_Admin_CompIdTooLong,
        answer(&out, &session, "ZIX", 30, &fields, msg_type.Logon),
    );
    try std.testing.expectEqual(@as(u32, 1), session.seq_out);
}

test "zix fix: admin, Logout reply closes the session" {
    var out: [wire.MAX_MSG_SIZE]u8 = undefined;
    var session = testLoggedOn();

    const reply = try answer(&out, &session, "ZIX", 30, &.{}, msg_type.Logout);

    try std.testing.expectEqualStrings("5", (try testGet(reply.bytes, .MsgType)).?);
    try std.testing.expect(reply.close);
}

test "zix fix: admin, Heartbeat reply keeps the TestReqID" {
    var out: [wire.MAX_MSG_SIZE]u8 = undefined;
    var session = testLoggedOn();
    const fields = [_]Field{
        .{
            .tag = .TestReqID,
            .value = "T1",
        },
    };

    const reply = try answer(&out, &session, "ZIX", 30, &fields, msg_type.Heartbeat);
    
    try std.testing.expectEqualStrings("0", (try testGet(reply.bytes, .MsgType)).?);
    try std.testing.expectEqualStrings("T1", (try testGet(reply.bytes, .TestReqID)).?);
}

test "zix fix: admin, Heartbeat reply without TestReqID carries none" {
    var out: [wire.MAX_MSG_SIZE]u8 = undefined;
    var session = testLoggedOn();

    const reply = try answer(&out, &session, "ZIX", 30, &.{}, msg_type.Heartbeat);

    try std.testing.expect((try testGet(reply.bytes, .TestReqID)) == null);
}

test "zix fix: admin, TestRequest is answered with a Heartbeat" {
    var out: [wire.MAX_MSG_SIZE]u8 = undefined;
    var session = testLoggedOn();
    const fields = [_]Field{
        .{
            .tag = .TestReqID,
            .value = "PING",
        },
    };

    const reply = try answer(&out, &session, "ZIX", 30, &fields, msg_type.TestRequest);
    
    try std.testing.expectEqualStrings("0", (try testGet(reply.bytes, .MsgType)).?);
    try std.testing.expectEqualStrings("PING", (try testGet(reply.bytes, .TestReqID)).?);
    try std.testing.expectEqualStrings("TestRequest", reply.label);
}

test "zix fix: admin, echo strips the session header" {
    var out: [wire.MAX_MSG_SIZE]u8 = undefined;
    var session = testLoggedOn();
    const fields = [_]Field{
        .{
            .tag = .BeginString,
            .value = "FIX.4.2",
        },
        .{
            .tag = .MsgType,
            .value = "D",
        },
        .{
            .tag = .SenderCompID,
            .value = "CLIENT",
        },
        .{
            .tag = .MsgSeqNum,
            .value = "9",
        },
        .{
            .tag = .Symbol,
            .value = "AAPL",
        },
        .{
            .tag = .CheckSum,
            .value = "000",
        },
    };

    const reply = try answer(&out, &session, "ZIX", 30, &fields, "D");
    
    try std.testing.expectEqualStrings("D", (try testGet(reply.bytes, .MsgType)).?);
    try std.testing.expectEqualStrings("AAPL", (try testGet(reply.bytes, .Symbol)).?);
    try std.testing.expectEqualStrings("1", (try testGet(reply.bytes, .MsgSeqNum)).?);
    try std.testing.expectEqualStrings("ZIX", (try testGet(reply.bytes, .SenderCompID)).?);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, reply.bytes, "49="));
    try std.testing.expectEqualStrings("msg", reply.label);
}

test "zix fix: admin, each reply takes the next sequence" {
    var out: [wire.MAX_MSG_SIZE]u8 = undefined;
    var session = testLoggedOn();

    _ = try answer(&out, &session, "ZIX", 30, &.{}, msg_type.Heartbeat);
    const reply = try answer(&out, &session, "ZIX", 30, &.{}, msg_type.Heartbeat);

    try std.testing.expectEqualStrings("2", (try testGet(reply.bytes, .MsgSeqNum)).?);
    try std.testing.expectEqual(@as(u32, 3), session.seq_out);
}

test "zix fix: admin, a reply past the buffer is MessageTooLarge" {
    var out: [16]u8 = undefined;
    var session = testLoggedOn();

    try std.testing.expectError(
        Error.ZixFix_Admin_MessageTooLarge,
        answer(&out, &session, "ZIX", 30, &.{}, msg_type.Heartbeat),
    );
    try std.testing.expectEqual(@as(u32, 1), session.seq_out);
}

test "zix fix: admin, idle sends a TestRequest first" {
    var out: [wire.MAX_MSG_SIZE]u8 = undefined;
    var session = testLoggedOn();

    const reply = try idle(&out, &session, "ZIX");
    
    try std.testing.expectEqualStrings("1", (try testGet(reply.bytes, .MsgType)).?);
    try std.testing.expectEqualStrings("1", (try testGet(reply.bytes, .TestReqID)).?);
    try std.testing.expect(!reply.close);
    try std.testing.expect(session.sent_test_request);
}

test "zix fix: admin, idle after an unanswered TestRequest logs out" {
    var out: [wire.MAX_MSG_SIZE]u8 = undefined;
    var session = testLoggedOn();
    _ = try idle(&out, &session, "ZIX");

    const reply = try idle(&out, &session, "ZIX");

    try std.testing.expectEqualStrings("5", (try testGet(reply.bytes, .MsgType)).?);
    try std.testing.expect(reply.close);
}

