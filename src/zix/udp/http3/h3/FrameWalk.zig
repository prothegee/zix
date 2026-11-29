//! ZIX Http3 h3 FrameWalk
//!
//! ### file: src/zix/udp/http3/h3/FrameWalk.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Walks the HTTP/3 frames of a request stream. Both request decodes use it, so
//! they agree on what a frame and a cut frame are.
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
const varint = @import("../quic/varint.zig");
const StreamFrame = @import("StreamFrame.zig");

// --------------------------------------------------------- //
// Fields:

/// The stream bytes present.
total: usize,
/// The next frame start.
pos: usize = 0,
/// False once a frame header failed to read or a frame ran past the bytes. A
/// request is never whole after that.
intact: bool = true,

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// Read one frame header field, clearing `intact` when it is cut.
fn field(self: *Self, stream: []const u8, at: usize) ?varint.Varint {
    return varint.read(stream[at..self.total]) catch |err| switch (err) {
        error.ZixHttp3_Varint_Truncated => {
            self.intact = false;

            return null;
        },
    };
}

// --------------------------------------------------------- //
// Public:

/// The next frame of `stream`.
///
/// Param:
/// stream - []const u8 (the request stream bytes, at least `total` long)
///
/// Return:
/// - ?StreamFrame (null at the end or on a cut header)
pub fn next(self: *Self, stream: []const u8) ?StreamFrame {
    if (self.pos >= self.total) return null;

    const kind = self.field(stream, self.pos) orelse return null;
    var at = self.pos + kind.len;

    const len = self.field(stream, at) orelse return null;
    at += len.len;

    if (len.value > self.total - at) {
        self.intact = false;
        self.pos = self.total;

        return .{
            .kind = kind.value,
            .start = at,
            .len = self.total - at,
            .cut = true,
        };
    }

    const declared: usize = @intCast(len.value);
    self.pos = at + declared;

    return .{
        .kind = kind.value,
        .start = at,
        .len = declared,
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 h3: FrameWalk, walks whole frames" {
    const stream = [_]u8{ 0x00, 0x02, 'a', 'b', 0x01, 0x00 };
    var walk: Self = .{
        .total = stream.len,
    };

    const first = walk.next(&stream).?;
    const second = walk.next(&stream).?;

    try std.testing.expectEqual(@as(usize, 2), first.start);
    try std.testing.expectEqual(@as(usize, 2), first.len);
    try std.testing.expectEqual(@as(u64, 0x01), second.kind);
    try std.testing.expect(walk.next(&stream) == null);
    try std.testing.expect(walk.intact);
}

test "zix http3 h3: FrameWalk, a frame past the bytes is cut" {
    const stream = [_]u8{ 0x00, 0x10, 'a', 'b' };
    var walk: Self = .{
        .total = stream.len,
    };
    const frame = walk.next(&stream).?;

    try std.testing.expect(frame.cut);
    try std.testing.expectEqual(@as(usize, 2), frame.len);
    try std.testing.expect(!walk.intact);
    try std.testing.expect(walk.next(&stream) == null);
}

test "zix http3 h3: FrameWalk, a cut header ends the walk" {
    const stream = [_]u8{ 0x00, 0x40 };
    var walk: Self = .{
        .total = stream.len,
    };

    try std.testing.expect(walk.next(&stream) == null);
    try std.testing.expect(!walk.intact);
}

test "zix http3 h3: FrameWalk, a huge declared length is cut" {
    const stream = [_]u8{ 0x00, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff };
    var walk: Self = .{
        .total = stream.len,
    };

    try std.testing.expect(walk.next(&stream).?.cut);
}

