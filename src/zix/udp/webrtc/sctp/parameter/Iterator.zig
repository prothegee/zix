//! ZIX Webrtc sctp parameter Iterator
//!
//! ### file: src/zix/udp/webrtc/sctp/parameter/Iterator.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Walks the parameters of a validated region.
//!
//! ### note:
//!
//! - Only construct this over a region `validate` has accepted.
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
const Parameter = @import("Parameter.zig");
const Type = @import("type.zig").Type;
const parameter = @import("../parameter.zig");

// --------------------------------------------------------- //
// Fields:

region: []const u8,
pos: usize = 0,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// The next parameter, or null at the end of the region.
///
/// Return:
/// - ?Parameter
pub fn next(self: *Self) ?Parameter {
    if (self.region.len - self.pos < parameter.HEADER_LEN) return null;

    const start = self.pos;
    const kind: Type = @fromBackingInt(
        @intCast(std.mem.readInt(u16, self.region[start..][0..2], .big)),
    );
    const len = std.mem.readInt(u16, self.region[start + 2 ..][0..2], .big);
    const advance = parameter.paddedLen(len);

    self.pos += if (self.region.len - start < advance) self.region.len - start else advance;

    return .{
        .kind = kind,
        .value = self.region[start + parameter.HEADER_LEN ..][0 .. len - parameter.HEADER_LEN],
        .offset = start,
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: parameter validate, the last parameter may arrive without its padding" {
    var buf: [16]u8 = undefined;
    const first = try parameter.write(&buf, .FORWARD_TSN_SUPPORTED, &.{});
    _ = try parameter.write(buf[first.len..], .HEARTBEAT_INFO, "xyz");

    // 4 for the flag, then 7 of a 7-byte parameter whose single padding byte was left off.
    const region = buf[0..11];
    try parameter.validate(region);

    var iterator = Self{ .region = region };
    _ = iterator.next().?;

    try std.testing.expectEqualStrings("xyz", iterator.next().?.value);
    try std.testing.expect(iterator.next() == null);
}

