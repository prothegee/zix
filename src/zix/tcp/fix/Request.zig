//! ZIX fix Request
//!
//! ### file: src/zix/tcp/fix/Request.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Zero-copy view over the parsed fields of one received FIX message, handed
//! to a routed handler.
//!
//! ### note:
//!
//! The fields borrow the receive buffer. Copy a value out before the handler
//! returns if it must outlive the message.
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
const Field = @import("Field.zig");
const Tag = @import("tag.zig").Tag;
const parser = @import("parser.zig");

// --------------------------------------------------------- //
// Fields:

/// Parsed fields of the message, in wire order.
fields: []const Field,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// Value of the first field with tag.
///
/// Param:
/// tag - Tag (field to find)
///
/// Return:
/// - []const u8 (the value)
/// - null when the message has no such field
pub fn getField(self: Self, tag: Tag) ?[]const u8 {
    return parser.getField(self.fields, tag);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix fix: Request, getField finds a tag" {
    const fields = [_]Field{
        .{
            .tag = .MsgType,
            .value = "D",
        },
        .{
            .tag = .Symbol,
            .value = "AAPL",
        },
    };
    const req: Self = .{ .fields = &fields };

    try std.testing.expectEqualStrings("AAPL", req.getField(.Symbol).?);
}

test "zix fix: Request, getField for a missing tag is null" {
    const fields = [_]Field{
        .{
            .tag = .MsgType,
            .value = "D",
        },
    };
    const req: Self = .{ .fields = &fields };

    try std.testing.expect(req.getField(.ClOrdID) == null);
}

test "zix fix: Request, getField on no fields is null" {
    const req: Self = .{ .fields = &.{} };

    try std.testing.expect(req.getField(.MsgType) == null);
}

