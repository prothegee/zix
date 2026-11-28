//! ZIX fix Response
//!
//! ### file: src/zix/tcp/fix/Response.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Reply builder handed to a routed handler: builds one FIX message and writes
//! it to the peer.
//!
//! ### note:
//!
//! sender_comp_id is the peer (the outgoing target), target_comp_id is our own
//! comp_id (the outgoing sender), the same naming as the old tree. sent tells
//! the engine not to add a Reject after a handler error.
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
const builder = @import("builder.zig");
const writer = @import("writer.zig");
const BuildField = @import("BuildField.zig");

// --------------------------------------------------------- //
// Fields:

/// SenderCompID of the peer, from its Logon (tag 49).
sender_comp_id: []const u8,
/// Our own SenderCompID, the server comp_id.
target_comp_id: []const u8,
/// Connection fd. Engine use only.
_fd: std.posix.fd_t,
/// Outbound MsgSeqNum of the session. Engine use only.
_seq_out: *u32,
/// Io backend of the connection. Engine use only.
_io: std.Io,
/// Whether a message for the request in flight reached the write path.
sent: bool = false,

const Self = @This();

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// E.Q.: error.ZixFix_Builder_MessageTooLarge
    ZixFix_Response_MessageTooLarge,
    /// E.Q.: error.ZixFix_Writer_BrokenPipe
    ZixFix_Response_BrokenPipe,
};

/// Build and send one FIX message to the peer.
///
/// Note:
/// - A built message takes the next MsgSeqNum and sets sent, even when the
///   write then fails.
///
/// Param:
/// msg_type - []const u8 (tag 35 value, e.g. zix.Fix.MsgType.ExecutionReport)
/// extra - []const BuildField (body fields after the standard header)
///
/// Return:
/// - void
/// - Error.ZixFix_Response_MessageTooLarge when the message does not fit
///   wire.MAX_MSG_SIZE
/// - Error.ZixFix_Response_BrokenPipe when the peer is gone
pub fn sendMessage(self: *Self, msg_type: []const u8, extra: []const BuildField) Error!void {
    var out: [wire.MAX_MSG_SIZE]u8 = undefined;
    const len = builder.buildMessage(
        &out,
        self.target_comp_id,
        self.sender_comp_id,
        self._seq_out.*,
        msg_type,
        extra,
    ) catch |err| switch (err) {
        error.ZixFix_Builder_MessageTooLarge => return Error.ZixFix_Response_MessageTooLarge,
    };

    self._seq_out.* +%= 1;
    self.sent = true;

    writer.writeAllFD(self._io, self._fd, out[0..len]) catch |err| switch (err) {
        error.ZixFix_Writer_BrokenPipe => return Error.ZixFix_Response_BrokenPipe,
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const builtin = @import("builtin");
const msg_type_mod = @import("msg_type.zig");
const socket_pair = @import("../../utils/socket/pair.zig");

const posix_only = builtin.target.os.tag != .windows;

fn testPair() ![2]std.posix.fd_t {
    var fds: [2]std.posix.fd_t = undefined;
    try socket_pair.open(std.testing.io, &fds);

    return fds;
}

fn testClose(fd: std.posix.fd_t) void {
    _ = std.posix.system.close(fd);
}

fn testResponse(fd: std.posix.fd_t, seq: *u32) Self {
    return .{
        .sender_comp_id = "CLIENT",
        .target_comp_id = "SERVER",
        ._fd = fd,
        ._seq_out = seq,
        ._io = std.testing.io,
    };
}

test "zix fix: Response, sendMessage is byte-identical to buildMessage" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer testClose(fds[0]);
    defer testClose(fds[1]);

    const extra = [_]BuildField{
        .{
            .tag = .ClOrdID,
            .value = "ORD1",
        },
    };
    var seq: u32 = 1;
    var res = testResponse(fds[1], &seq);
    try res.sendMessage(msg_type_mod.ExecutionReport, &extra);

    var got: [wire.MAX_MSG_SIZE]u8 = undefined;
    const got_len = try std.posix.read(fds[0], &got);

    var expected: [wire.MAX_MSG_SIZE]u8 = undefined;
    const expected_len = try builder.buildMessage(
        &expected,
        "SERVER",
        "CLIENT",
        1,
        msg_type_mod.ExecutionReport,
        &extra,
    );
    try std.testing.expectEqualStrings(expected[0..expected_len], got[0..got_len]);
}

test "zix fix: Response, sendMessage advances the sequence" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer testClose(fds[0]);
    defer testClose(fds[1]);

    var seq: u32 = 7;
    var res = testResponse(fds[1], &seq);
    try res.sendMessage(msg_type_mod.Heartbeat, &.{});

    try std.testing.expectEqual(@as(u32, 8), seq);
}

test "zix fix: Response, sendMessage marks sent" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer testClose(fds[0]);
    defer testClose(fds[1]);

    var seq: u32 = 1;
    var res = testResponse(fds[1], &seq);
    try std.testing.expect(!res.sent);

    try res.sendMessage(msg_type_mod.Heartbeat, &.{});

    try std.testing.expect(res.sent);
}

test "zix fix: Response, sendMessage to a dead peer is BrokenPipe" {
    if (comptime !posix_only) return error.SkipZigTest;

    const fds = try testPair();
    defer testClose(fds[1]);
    testClose(fds[0]);

    var seq: u32 = 1;
    var res = testResponse(fds[1], &seq);

    try std.testing.expectError(
        Error.ZixFix_Response_BrokenPipe,
        res.sendMessage(msg_type_mod.Heartbeat, &.{}),
    );
}

test "zix fix: Response, sendMessage past MAX_MSG_SIZE is MessageTooLarge" {
    if (comptime !posix_only) return error.SkipZigTest;

    const big: [wire.MAX_MSG_SIZE]u8 = @splat('x');
    const extra = [_]BuildField{
        .{
            .tag = .Text,
            .value = &big,
        },
    };
    var seq: u32 = 1;
    var res = testResponse(-1, &seq);

    try std.testing.expectError(
        Error.ZixFix_Response_MessageTooLarge,
        res.sendMessage(msg_type_mod.Heartbeat, &extra),
    );
    try std.testing.expect(!res.sent);
    try std.testing.expectEqual(@as(u32, 1), seq);
}

