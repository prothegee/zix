//! ZIX Webrtc stun message AttributeIterator
//!
//! ### file: src/zix/udp/webrtc/stun/message/AttributeIterator.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Walks the attribute region of an already validated message, so `next` cannot fail.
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
const Attribute = @import("Attribute.zig");
const AttributeType = @import("attribute_type.zig").AttributeType;
const message = @import("../message.zig");

// --------------------------------------------------------- //
// Fields:

bytes: []const u8,
pos: usize,

const Self = @This();

// --------------------------------------------------------- //
// Public:

pub fn next(self: *Self) ?Attribute {
    if (self.pos + message.ATTRIBUTE_HEADER_LEN > self.bytes.len) return null;

    const kind: AttributeType = @fromBackingInt(@intCast(
        std.mem.readInt(u16, self.bytes[self.pos..][0..2], .big),
    ));
    const value_len = std.mem.readInt(u16, self.bytes[self.pos + 2 ..][0..2], .big);
    const value_start = self.pos + message.ATTRIBUTE_HEADER_LEN;
    const attr: Attribute = .{
        .kind = kind,
        .value = self.bytes[value_start..][0..value_len],
        .offset = self.pos,
    };

    self.pos = value_start + message.padTo4(value_len);

    return attr;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc stun: AttributeIterator, steps over the padding of a value" {
    // USERNAME with a 1 byte value and 3 pad bytes, then an empty USE-CANDIDATE.
    const bytes = [_]u8{ 0, 6, 0, 1, 'a', 0, 0, 0, 0, 0x25, 0, 0 };
    var iterator: Self = .{
        .bytes = &bytes,
        .pos = 0,
    };

    try std.testing.expectEqualStrings("a", iterator.next().?.value);

    const second = iterator.next().?;
    try std.testing.expectEqual(AttributeType.USE_CANDIDATE, second.kind);
    try std.testing.expectEqual(@as(usize, 8), second.offset);
    try std.testing.expect(iterator.next() == null);
}

test "zix webrtc stun: AttributeIterator, a region shorter than one header is the end" {
    var iterator: Self = .{
        .bytes = &.{ 0, 6, 0 },
        .pos = 0,
    };

    try std.testing.expect(iterator.next() == null);
}

