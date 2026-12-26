//! ZIX Udp packet
//!
//! ### file: src/zix/udp/packet.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Byte order conversion for a caller-defined extern struct packet.
//!
//! ### note:
//!
//! Integer and float fields swap, array elements too. A u8 array (an id or a
//! byte string) never swaps. Other field kinds (bool, nested struct) are left
//! as they are.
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
const builtin = @import("builtin");
const Endianness = @import("endianness.zig").Endianness;

// --------------------------------------------------------- //
// Private:

/// Swap every field of the struct at ptr.
fn swapFields(comptime T: type, ptr: *T) void {
    const info = @typeInfo(T).@"struct";

    inline for (info.field_names, info.field_types) |field_name, FieldType| {
        swapField(FieldType, &@field(ptr.*, field_name));
    }
}

/// Swap one value: an int, a float, or the elements of an array.
fn swapField(comptime T: type, ptr: *T) void {
    switch (@typeInfo(T)) {
        .int => ptr.* = @byteSwap(ptr.*),
        .float => |info| {
            const Bits = @Int(.unsigned, info.bits);

            ptr.* = @bitCast(@byteSwap(@as(Bits, @bitCast(ptr.*))));
        },
        .array => |info| {
            // A u8 array is a byte string, it has no byte order.
            if (@sizeOf(info.child) > 1) {
                for (ptr) |*element| swapField(info.child, element);
            }
        },
        else => {},
    }
}

// --------------------------------------------------------- //
// Public:

/// Convert a packet to the wire byte order before it is sent.
///
/// Note:
/// - No-op for .NATIVE, or when the host order already matches.
///
/// Param:
/// Packet - comptime type (the caller extern struct)
/// pkt - Packet (packet in host byte order)
/// endianness - Endianness (wire byte order)
///
/// Return:
/// - Packet (a copy in the wire byte order)
pub fn toEndian(comptime Packet: type, pkt: Packet, endianness: Endianness) Packet {
    if (endianness == .NATIVE) return pkt;

    const native = builtin.cpu.arch.endian();
    const target: std.builtin.Endian = if (endianness == .LITTLE) .little else .big;
    if (native == target) return pkt;

    var result = pkt;
    swapFields(Packet, &result);

    return result;
}

/// Convert a received packet from the wire byte order to the host order.
///
/// Note:
/// - A byte swap is its own inverse, so this is toEndian.
///
/// Param:
/// Packet - comptime type (the caller extern struct)
/// pkt - Packet (packet in the wire byte order)
/// endianness - Endianness (wire byte order)
///
/// Return:
/// - Packet (a copy in host byte order)
pub fn fromEndian(comptime Packet: type, pkt: Packet, endianness: Endianness) Packet {
    return toEndian(Packet, pkt, endianness);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

// The reserved bytes sit where the compiler would pad: padding holds no defined
// value, so a byte compare of two copies would fail at random.
const TestPacket = extern struct {
    id: [4]u8,
    value: i32,
    ratio: f32,
    reserved: [4]u8,
    coords: [2]f64,
};

const TestFlags = extern struct {
    ready: bool,
    pad: [3]u8,
    count: u16,
    marks: [2]u16,
};

/// The byte order that is not the host order.
const NON_NATIVE: Endianness = if (builtin.cpu.arch.endian() == .little) .BIG else .LITTLE;

/// The byte order that is the host order.
const HOST: Endianness = if (builtin.cpu.arch.endian() == .little) .LITTLE else .BIG;

comptime {
    std.debug.assert(@sizeOf(TestPacket) == 4 + 4 + 4 + 4 + 2 * 8);
}

fn testPacket() TestPacket {
    return .{
        .id = "abcd".*,
        .value = 0x01020304,
        .ratio = 1.5,
        .reserved = @splat(0),
        .coords = .{
            1.0,
            -2.0,
        },
    };
}

test "zix udp: packet, NATIVE is a no-op" {
    const pkt = testPacket();
    const result = toEndian(TestPacket, pkt, .NATIVE);

    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&pkt), std.mem.asBytes(&result));
}

test "zix udp: packet, the host byte order is a no-op" {
    const pkt = testPacket();
    const result = toEndian(TestPacket, pkt, HOST);

    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&pkt), std.mem.asBytes(&result));
}

test "zix udp: packet, u8 array fields are never byte-swapped" {
    const pkt = testPacket();
    const result = toEndian(TestPacket, pkt, NON_NATIVE);

    try std.testing.expectEqualSlices(u8, &pkt.id, &result.id);
}

test "zix udp: packet, non-native order swaps integer fields" {
    const pkt = testPacket();
    const result = toEndian(TestPacket, pkt, NON_NATIVE);

    try std.testing.expectEqual(@byteSwap(pkt.value), result.value);
}

test "zix udp: packet, non-native order swaps float fields" {
    const pkt = testPacket();
    const result = toEndian(TestPacket, pkt, NON_NATIVE);
    const expected: f32 = @bitCast(@byteSwap(@as(u32, @bitCast(pkt.ratio))));

    try std.testing.expectEqual(@as(u32, @bitCast(expected)), @as(u32, @bitCast(result.ratio)));
}

test "zix udp: packet, non-native order swaps float array elements" {
    const pkt = testPacket();
    const result = toEndian(TestPacket, pkt, NON_NATIVE);
    const first: u64 = @byteSwap(@as(u64, @bitCast(pkt.coords[0])));
    const second: u64 = @byteSwap(@as(u64, @bitCast(pkt.coords[1])));

    try std.testing.expectEqual(first, @as(u64, @bitCast(result.coords[0])));
    try std.testing.expectEqual(second, @as(u64, @bitCast(result.coords[1])));
}

test "zix udp: packet, non-native order swaps u16 array elements" {
    const flags: TestFlags = .{
        .ready = true,
        .pad = @splat(0),
        .count = 0x0102,
        .marks = .{
            0x0304,
            0x0506,
        },
    };
    const result = toEndian(TestFlags, flags, NON_NATIVE);

    try std.testing.expectEqual(@as(u16, 0x0201), result.count);
    try std.testing.expectEqual(@as(u16, 0x0403), result.marks[0]);
    try std.testing.expectEqual(@as(u16, 0x0605), result.marks[1]);
}

test "zix udp: packet, a bool field is left as it is" {
    const flags: TestFlags = .{
        .ready = true,
        .pad = @splat(0),
        .count = 1,
        .marks = @splat(0),
    };
    const result = toEndian(TestFlags, flags, NON_NATIVE);

    try std.testing.expect(result.ready);
}

test "zix udp: packet, LITTLE round-trip is identity" {
    const pkt = testPacket();
    const back = fromEndian(TestPacket, toEndian(TestPacket, pkt, .LITTLE), .LITTLE);

    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&pkt), std.mem.asBytes(&back));
}

test "zix udp: packet, BIG round-trip is identity" {
    const pkt = testPacket();
    const back = fromEndian(TestPacket, toEndian(TestPacket, pkt, .BIG), .BIG);

    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&pkt), std.mem.asBytes(&back));
}

test "zix udp: packet, fromEndian matches toEndian" {
    const pkt = testPacket();
    const sent = toEndian(TestPacket, pkt, NON_NATIVE);
    const read = fromEndian(TestPacket, pkt, NON_NATIVE);

    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&sent), std.mem.asBytes(&read));
}

