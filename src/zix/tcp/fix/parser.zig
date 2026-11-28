//! ZIX fix parser
//!
//! ### file: src/zix/tcp/fix/parser.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Zero-copy FIX message parsing: find the end of one message, split it into
//! fields, and look a field up by tag.
//!
//! ### note:
//!
//! Parsed values are slices of the caller buffer, nothing is copied. A message
//! ends at the SOH after the CheckSum (tag 10) field.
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
const Field = @import("Field.zig");
const Tag = @import("tag.zig").Tag;

// --------------------------------------------------------- //
// Private:

/// The SOH that ends the last body field, then the CheckSum tag.
const TRAILER_MARK: []const u8 = .{wire.SOH} ++ "10=";

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The message holds more fields than the output slice
    ZixFix_Parser_TooManyFields,
    /// A tag is not a decimal number that fits u16
    ZixFix_Parser_BadTag,
};

/// Index of the SOH in front of the CheckSum (tag 10) field.
///
/// Param:
/// buf - []const u8 (raw bytes, one message or more)
///
/// Return:
/// - usize (index of that SOH)
/// - null when buf has no CheckSum field yet
pub fn trailerStart(buf: []const u8) ?usize {
    return std.mem.indexOf(u8, buf, TRAILER_MARK);
}

/// Scan buf for the end of the first complete FIX message.
///
/// Param:
/// buf - []const u8 (received bytes)
///
/// Return:
/// - usize (one past the SOH that ends the CheckSum field)
/// - null when no complete message is in buf yet
pub fn findMessageEnd(buf: []const u8) ?usize {
    const start = trailerStart(buf) orelse return null;
    const end = std.mem.indexOfScalarPos(u8, buf, start + TRAILER_MARK.len, wire.SOH) orelse
        return null;

    return end + 1;
}

/// Parse the tag=value fields of buf into out.
///
/// Note:
/// - Each value is a slice of buf. A trailing field without its SOH is not
///   parsed.
///
/// Param:
/// buf - []const u8 (one raw message)
/// out - []Field (destination)
///
/// Return:
/// - usize (fields written to out)
/// - Error.ZixFix_Parser_TooManyFields when out is full before buf ends
/// - Error.ZixFix_Parser_BadTag when a tag is not a u16 number
pub fn parseFields(buf: []const u8, out: []Field) Error!usize {
    var count: usize = 0;
    var pos: usize = 0;
    while (pos < buf.len) {
        if (count >= out.len) return Error.ZixFix_Parser_TooManyFields;

        const eq = std.mem.indexOfScalarPos(u8, buf, pos, '=') orelse break;
        const soh = std.mem.indexOfScalarPos(u8, buf, eq + 1, wire.SOH) orelse break;
        const tag_num = std.fmt.parseInt(u16, buf[pos..eq], 10) catch |err| switch (err) {
            error.Overflow,
            error.InvalidCharacter,
            => return Error.ZixFix_Parser_BadTag,
        };

        out[count] = .{
            .tag = @enumFromInt(tag_num),
            .value = buf[eq + 1 .. soh],
        };
        count += 1;
        pos = soh + 1;
    }

    return count;
}

/// Value of the first field with tag.
///
/// Param:
/// fields - []const Field (parsed fields)
/// tag - Tag (field to find)
///
/// Return:
/// - []const u8 (the value)
/// - null when no field has tag
pub fn getField(fields: []const Field, tag: Tag) ?[]const u8 {
    for (fields) |field| {
        if (field.tag == tag) return field.value;
    }

    return null;
}

/// MsgSeqNum (tag 34) of a parsed message, for the session log.
///
/// Param:
/// fields - []const Field (parsed fields)
///
/// Return:
/// - u64 (the sequence number, 0 when missing or not a number)
pub fn seqNum(fields: []const Field) u64 {
    const text = getField(fields, .MsgSeqNum) orelse return 0;

    return std.fmt.parseInt(u64, text, 10) catch |err| switch (err) {
        error.Overflow,
        error.InvalidCharacter,
        => 0,
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix fix: parser, findMessageEnd on an empty buffer is null" {
    try std.testing.expect(findMessageEnd("") == null);
}

test "zix fix: parser, findMessageEnd without tag 10 is null" {
    try std.testing.expect(findMessageEnd("8=FIX.4.2\x019=5\x0135=A\x01") == null);
}

test "zix fix: parser, findMessageEnd with an unterminated tag 10 is null" {
    try std.testing.expect(findMessageEnd("8=FIX.4.2\x0135=A\x0110=12") == null);
}

test "zix fix: parser, findMessageEnd finds the end of one message" {
    const buf = "8=FIX.4.2\x019=5\x0135=A\x0110=123\x01";

    try std.testing.expectEqual(@as(?usize, buf.len), findMessageEnd(buf));
}

test "zix fix: parser, findMessageEnd stops at the first of two messages" {
    const first = "8=FIX.4.2\x019=5\x0135=A\x0110=001\x01";
    const second = "8=FIX.4.2\x019=5\x0135=5\x0110=002\x01";

    try std.testing.expectEqual(@as(?usize, first.len), findMessageEnd(first ++ second));
}

test "zix fix: parser, trailerStart points at the SOH before tag 10" {
    const buf = "35=0\x0110=000\x01";

    try std.testing.expectEqual(@as(?usize, 4), trailerStart(buf));
}

test "zix fix: parser, parseFields extracts every tag=value pair" {
    const msg = "8=FIX.4.2\x019=5\x0135=A\x0149=CLIENT\x0156=SERVER\x0134=1\x01";
    var fields: [16]Field = undefined;

    const count = try parseFields(msg, &fields);

    try std.testing.expectEqual(@as(usize, 6), count);
    try std.testing.expectEqual(Tag.BeginString, fields[0].tag);
    try std.testing.expectEqualStrings("FIX.4.2", fields[0].value);
    try std.testing.expectEqual(Tag.MsgType, fields[2].tag);
    try std.testing.expectEqualStrings("A", fields[2].value);
    try std.testing.expectEqual(Tag.TargetCompID, fields[4].tag);
    try std.testing.expectEqualStrings("SERVER", fields[4].value);
}

test "zix fix: parser, parseFields values borrow the buffer" {
    const msg = "55=AAPL\x01";
    var fields: [1]Field = undefined;

    _ = try parseFields(msg, &fields);

    try std.testing.expectEqual(@intFromPtr(msg.ptr + 3), @intFromPtr(fields[0].value.ptr));
}

test "zix fix: parser, parseFields skips a trailing field without SOH" {
    var fields: [4]Field = undefined;

    try std.testing.expectEqual(@as(usize, 1), try parseFields("35=A\x0149=CL", &fields));
}

test "zix fix: parser, parseFields keeps an empty value" {
    var fields: [1]Field = undefined;

    _ = try parseFields("58=\x01", &fields);

    try std.testing.expectEqual(@as(usize, 0), fields[0].value.len);
}

test "zix fix: parser, parseFields non-numeric tag is BadTag" {
    var fields: [4]Field = undefined;

    try std.testing.expectError(
        Error.ZixFix_Parser_BadTag,
        parseFields("bad=value\x01", &fields),
    );
}

test "zix fix: parser, parseFields tag past u16 is BadTag" {
    var fields: [4]Field = undefined;

    try std.testing.expectError(
        Error.ZixFix_Parser_BadTag,
        parseFields("70000=x\x01", &fields),
    );
}

test "zix fix: parser, parseFields past the output slice is TooManyFields" {
    var fields: [2]Field = undefined;

    try std.testing.expectError(
        Error.ZixFix_Parser_TooManyFields,
        parseFields("8=FIX.4.2\x0135=A\x0149=C\x01", &fields),
    );
}

test "zix fix: parser, parseFields fills the output slice exactly" {
    var fields: [2]Field = undefined;

    const count = try parseFields("8=FIX.4.2\x0135=A\x01", &fields);
    try std.testing.expectEqual(@as(usize, 2), count);
}

test "zix fix: parser, getField finds a tag" {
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
    };

    try std.testing.expectEqualStrings("D", getField(&fields, .MsgType).?);
    try std.testing.expectEqualStrings("CLIENT", getField(&fields, .SenderCompID).?);
}

test "zix fix: parser, getField returns the first of a repeated tag" {
    const fields = [_]Field{
        .{
            .tag = .Text,
            .value = "first",
        },
        .{
            .tag = .Text,
            .value = "second",
        },
    };

    try std.testing.expectEqualStrings("first", getField(&fields, .Text).?);
}

test "zix fix: parser, getField for an absent tag is null" {
    const fields = [_]Field{
        .{
            .tag = .BeginString,
            .value = "FIX.4.2",
        },
    };

    try std.testing.expect(getField(&fields, .MsgType) == null);
}

test "zix fix: parser, seqNum reads MsgSeqNum" {
    const fields = [_]Field{
        .{
            .tag = .MsgSeqNum,
            .value = "42",
        },
    };

    try std.testing.expectEqual(@as(u64, 42), seqNum(&fields));
}

test "zix fix: parser, seqNum without MsgSeqNum is 0" {
    try std.testing.expectEqual(@as(u64, 0), seqNum(&.{}));
}

test "zix fix: parser, seqNum of a non-numeric MsgSeqNum is 0" {
    const fields = [_]Field{
        .{
            .tag = .MsgSeqNum,
            .value = "x1",
        },
    };

    try std.testing.expectEqual(@as(u64, 0), seqNum(&fields));
}

