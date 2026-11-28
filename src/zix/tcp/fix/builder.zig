//! ZIX fix builder
//!
//! ### file: src/zix/tcp/fix/builder.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Build one complete FIX 4.2 message: header, body fields, BodyLength, and
//! CheckSum.
//!
//! ### note:
//!
//! SendingTime (tag 52) is the fixed value 20260520-00:00:00, the same bytes as
//! the old tree, so built messages stay byte-identical.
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
const checksum = @import("checksum.zig");
const BuildField = @import("BuildField.zig");

// --------------------------------------------------------- //
// Private:

/// SendingTime field written into every message.
const SENDING_TIME: []const u8 = "52=20260520-00:00:00\x01";

/// Format into buf at pos, return the bytes written.
fn put(buf: []u8, pos: usize, comptime fmt: []const u8, args: anytype) Error!usize {
    const written = std.fmt.bufPrint(buf[pos..], fmt, args) catch |err| switch (err) {
        error.NoSpaceLeft => return Error.ZixFix_Builder_MessageTooLarge,
    };

    return written.len;
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The message does not fit out, or the body is past wire.MAX_MSG_SIZE
    ZixFix_Builder_MessageTooLarge,
};

/// Build a complete FIX 4.2 message into out.
///
/// Param:
/// out - []u8 (destination)
/// sender - []const u8 (SenderCompID, tag 49)
/// target - []const u8 (TargetCompID, tag 56)
/// seq - u32 (MsgSeqNum, tag 34)
/// msgtype - []const u8 (MsgType, tag 35)
/// extra - []const BuildField (body fields after the standard header)
///
/// Return:
/// - usize (bytes written to out)
/// - Error.ZixFix_Builder_MessageTooLarge when the message does not fit
pub fn buildMessage(
    out: []u8,
    sender: []const u8,
    target: []const u8,
    seq: u32,
    msgtype: []const u8,
    extra: []const BuildField,
) Error!usize {
    var body: [wire.MAX_MSG_SIZE]u8 = undefined;
    var body_len: usize = 0;

    body_len += try put(&body, body_len, "35={s}\x01", .{msgtype});
    body_len += try put(&body, body_len, "49={s}\x01", .{sender});
    body_len += try put(&body, body_len, "56={s}\x01", .{target});
    body_len += try put(&body, body_len, "34={d}\x01", .{seq});
    body_len += try put(&body, body_len, SENDING_TIME, .{});
    for (extra) |field| {
        body_len += try put(&body, body_len, "{d}={s}\x01", .{
            @intFromEnum(field.tag),
            field.value,
        });
    }

    var pos: usize = 0;
    pos += try put(out, pos, "8={s}\x01", .{wire.VERSION});
    pos += try put(out, pos, "9={d}\x01", .{body_len});
    if (pos + body_len > out.len) return Error.ZixFix_Builder_MessageTooLarge;

    @memcpy(out[pos..][0..body_len], body[0..body_len]);
    pos += body_len;

    const sum = checksum.computeChecksum(out[0..pos]);
    pos += try put(out, pos, "10={d:0>3}\x01", .{sum});

    return pos;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const parser = @import("parser.zig");
const Field = @import("Field.zig");

test "zix fix: builder, message carries a verifiable checksum" {
    var out: [wire.MAX_MSG_SIZE]u8 = undefined;
    const extra = [_]BuildField{
        .{
            .tag = .EncryptMethod,
            .value = "0",
        },
        .{
            .tag = .HeartBtInt,
            .value = "30",
        },
    };

    const len = try buildMessage(&out, "SERVER", "CLIENT", 1, "A", &extra);

    try std.testing.expect(checksum.verifyChecksum(out[0..len]));
}

test "zix fix: builder, message parses back with MsgType and CompIDs" {
    var out: [wire.MAX_MSG_SIZE]u8 = undefined;
    const extra = [_]BuildField{
        .{
            .tag = .ClOrdID,
            .value = "ORD001",
        },
        .{
            .tag = .Symbol,
            .value = "AAPL",
        },
    };

    const len = try buildMessage(&out, "SRV", "CLT", 5, "D", &extra);

    var fields: [wire.MAX_FIELDS]Field = undefined;
    const count = try parser.parseFields(out[0..len], &fields);
    const parsed = fields[0..count];

    try std.testing.expectEqualStrings("D", parser.getField(parsed, .MsgType).?);
    try std.testing.expectEqualStrings("SRV", parser.getField(parsed, .SenderCompID).?);
    try std.testing.expectEqualStrings("CLT", parser.getField(parsed, .TargetCompID).?);
    try std.testing.expectEqualStrings("5", parser.getField(parsed, .MsgSeqNum).?);
    try std.testing.expectEqualStrings("ORD001", parser.getField(parsed, .ClOrdID).?);
    try std.testing.expectEqualStrings("AAPL", parser.getField(parsed, .Symbol).?);
}

test "zix fix: builder, message ends where findMessageEnd says" {
    var out: [wire.MAX_MSG_SIZE]u8 = undefined;

    const len = try buildMessage(&out, "S", "C", 1, "0", &.{});

    try std.testing.expectEqual(@as(?usize, len), parser.findMessageEnd(out[0..len]));
}

test "zix fix: builder, exact bytes of a Heartbeat" {
    var out: [wire.MAX_MSG_SIZE]u8 = undefined;

    const len = try buildMessage(&out, "S", "C", 1, "0", &.{});

    const expected = "8=FIX.4.2\x019=41\x0135=0\x0149=S\x0156=C\x0134=1\x01" ++
        "52=20260520-00:00:00\x0110=";
    try std.testing.expectEqualStrings(expected, out[0..expected.len]);
    try std.testing.expectEqual(expected.len + 4, len);
}

test "zix fix: builder, BodyLength counts tag 35 through the SOH before tag 10" {
    var out: [wire.MAX_MSG_SIZE]u8 = undefined;
    const extra = [_]BuildField{
        .{
            .tag = .EncryptMethod,
            .value = "0",
        },
    };

    const len = try buildMessage(&out, "SRV", "CLT", 1, "A", &extra);
    const raw = out[0..len];

    var fields: [wire.MAX_FIELDS]Field = undefined;
    const count = try parser.parseFields(raw, &fields);
    const body_len_text = parser.getField(fields[0..count], .BodyLength).?;
    const body_len = try std.fmt.parseInt(usize, body_len_text, 10);

    const body_start = std.mem.indexOf(u8, raw, "35=").?;
    const body_end = parser.trailerStart(raw).? + 1;
    try std.testing.expectEqual(body_end - body_start, body_len);
}

test "zix fix: builder, tampered byte fails the checksum" {
    var out: [wire.MAX_MSG_SIZE]u8 = undefined;

    const len = try buildMessage(&out, "S", "C", 1, "0", &.{});
    out[5] ^= 0xFF;

    try std.testing.expect(!checksum.verifyChecksum(out[0..len]));
}

test "zix fix: builder, a small output buffer is MessageTooLarge" {
    var out: [32]u8 = undefined;

    try std.testing.expectError(
        Error.ZixFix_Builder_MessageTooLarge,
        buildMessage(&out, "SENDER", "TARGET", 1, "0", &.{}),
    );
}

test "zix fix: builder, a body past MAX_MSG_SIZE is MessageTooLarge" {
    var out: [wire.MAX_MSG_SIZE * 2]u8 = undefined;
    const big: [wire.MAX_MSG_SIZE]u8 = @splat('x');
    const extra = [_]BuildField{
        .{
            .tag = .Text,
            .value = &big,
        },
    };

    try std.testing.expectError(
        Error.ZixFix_Builder_MessageTooLarge,
        buildMessage(&out, "S", "C", 1, "0", &extra),
    );
}

test "zix fix: builder, output with no room for tag 10 is MessageTooLarge" {
    var probe: [wire.MAX_MSG_SIZE]u8 = undefined;
    const full = try buildMessage(&probe, "S", "C", 1, "0", &.{});

    var out: [wire.MAX_MSG_SIZE]u8 = undefined;

    try std.testing.expectError(
        Error.ZixFix_Builder_MessageTooLarge,
        buildMessage(out[0 .. full - 1], "S", "C", 1, "0", &.{}),
    );
}

