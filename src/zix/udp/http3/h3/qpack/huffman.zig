//! ZIX Http3 h3 qpack huffman
//!
//! ### file: src/zix/udp/http3/h3/qpack/huffman.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The QPACK and HPACK Huffman decoder (RFC 7541 Appendix B), used for string
//! literals such as a request :path.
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

// --------------------------------------------------------- //
// Private:

/// The RFC 7541 Appendix B codes, indexed by byte value.
const CODES = [256]u32{
    0x1ff8,    0x7fffd8,  0xfffffe2,  0xfffffe3, 0xfffffe4, 0xfffffe5,  0xfffffe6,  0xfffffe7,
    0xfffffe8, 0xffffea,  0x3ffffffc, 0xfffffe9, 0xfffffea, 0x3ffffffd, 0xfffffeb,  0xfffffec,
    0xfffffed, 0xfffffee, 0xfffffef,  0xffffff0, 0xffffff1, 0xffffff2,  0x3ffffffe, 0xffffff3,
    0xffffff4, 0xffffff5, 0xffffff6,  0xffffff7, 0xffffff8, 0xffffff9,  0xffffffa,  0xffffffb,
    0x14,      0x3f8,     0x3f9,      0xffa,     0x1ff9,    0x15,       0xf8,       0x7fa,
    0x3fa,     0x3fb,     0xf9,       0x7fb,     0xfa,      0x16,       0x17,       0x18,
    0x0,       0x1,       0x2,        0x19,      0x1a,      0x1b,       0x1c,       0x1d,
    0x1e,      0x1f,      0x5c,       0xfb,      0x7ffc,    0x20,       0xffb,      0x3fc,
    0x1ffa,    0x21,      0x5d,       0x5e,      0x5f,      0x60,       0x61,       0x62,
    0x63,      0x64,      0x65,       0x66,      0x67,      0x68,       0x69,       0x6a,
    0x6b,      0x6c,      0x6d,       0x6e,      0x6f,      0x70,       0x71,       0x72,
    0xfc,      0x73,      0xfd,       0x1ffb,    0x7fff0,   0x1ffc,     0x3ffc,     0x22,
    0x7ffd,    0x3,       0x23,       0x4,       0x24,      0x5,        0x25,       0x26,
    0x27,      0x6,       0x74,       0x75,      0x28,      0x29,       0x2a,       0x7,
    0x2b,      0x76,      0x2c,       0x8,       0x9,       0x2d,       0x77,       0x78,
    0x79,      0x7a,      0x7b,       0x7ffe,    0x7fc,     0x3ffd,     0x1ffd,     0xffffffc,
    0xfffe6,   0x3fffd2,  0xfffe7,    0xfffe8,   0x3fffd3,  0x3fffd4,   0x3fffd5,   0x7fffd9,
    0x3fffd6,  0x7fffda,  0x7fffdb,   0x7fffdc,  0x7fffdd,  0x7fffde,   0xffffeb,   0x7fffdf,
    0xffffec,  0xffffed,  0x3fffd7,   0x7fffe0,  0xffffee,  0x7fffe1,   0x7fffe2,   0x7fffe3,
    0x7fffe4,  0x1fffdc,  0x3fffd8,   0x7fffe5,  0x3fffd9,  0x7fffe6,   0x7fffe7,   0xffffef,
    0x3fffda,  0x1fffdd,  0xfffe9,    0x3fffdb,  0x3fffdc,  0x7fffe8,   0x7fffe9,   0x1fffde,
    0x7fffea,  0x3fffdd,  0x3fffde,   0xfffff0,  0x1fffdf,  0x3fffdf,   0x7fffeb,   0x7fffec,
    0x1fffe0,  0x1fffe1,  0x3fffe0,   0x1fffe2,  0x7fffed,  0x3fffe1,   0x7fffee,   0x7fffef,
    0xfffea,   0x3fffe2,  0x3fffe3,   0x3fffe4,  0x7ffff0,  0x3fffe5,   0x3fffe6,   0x7ffff1,
    0x3ffffe0, 0x3ffffe1, 0xfffeb,    0x7fff1,   0x3fffe7,  0x7ffff2,   0x3fffe8,   0x1ffffec,
    0x3ffffe2, 0x3ffffe3, 0x3ffffe4,  0x7ffffde, 0x7ffffdf, 0x3ffffe5,  0xfffff1,   0x1ffffed,
    0x7fff2,   0x1fffe3,  0x3ffffe6,  0x7ffffe0, 0x7ffffe1, 0x3ffffe7,  0x7ffffe2,  0xfffff2,
    0x1fffe4,  0x1fffe5,  0x3ffffe8,  0x3ffffe9, 0xffffffd, 0x7ffffe3,  0x7ffffe4,  0x7ffffe5,
    0xfffec,   0xfffff3,  0xfffed,    0x1fffe6,  0x3fffe9,  0x1fffe7,   0x1fffe8,   0x7ffff3,
    0x3fffea,  0x3fffeb,  0x1ffffee,  0x1ffffef, 0xfffff4,  0xfffff5,   0x3ffffea,  0x7ffff4,
    0x3ffffeb, 0x7ffffe6, 0x3ffffec,  0x3ffffed, 0x7ffffe7, 0x7ffffe8,  0x7ffffe9,  0x7ffffea,
    0x7ffffeb, 0xffffffe, 0x7ffffec,  0x7ffffed, 0x7ffffee, 0x7ffffef,  0x7fffff0,  0x3ffffee,
};

/// The code length in bits of each entry of CODES.
const BITS = [256]u8{
    13, 23, 28, 28, 28, 28, 28, 28, 28, 24, 30, 28, 28, 30, 28, 28,
    28, 28, 28, 28, 28, 28, 30, 28, 28, 28, 28, 28, 28, 28, 28, 28,
    6,  10, 10, 12, 13, 6,  8,  11, 10, 10, 8,  11, 8,  6,  6,  6,
    5,  5,  5,  6,  6,  6,  6,  6,  6,  6,  7,  8,  15, 6,  12, 10,
    13, 6,  7,  7,  7,  7,  7,  7,  7,  7,  7,  7,  7,  7,  7,  7,
    7,  7,  7,  7,  7,  7,  7,  7,  8,  7,  8,  13, 19, 13, 14, 6,
    15, 5,  6,  5,  6,  5,  6,  6,  6,  5,  7,  7,  6,  6,  6,  5,
    6,  7,  6,  5,  5,  6,  7,  7,  7,  7,  7,  15, 11, 14, 13, 28,
    20, 22, 20, 20, 22, 22, 22, 23, 22, 23, 23, 23, 23, 23, 24, 23,
    24, 24, 22, 23, 24, 23, 23, 23, 23, 21, 22, 23, 22, 23, 23, 24,
    22, 21, 20, 22, 22, 23, 23, 21, 23, 22, 22, 24, 21, 22, 23, 23,
    21, 21, 22, 21, 23, 22, 23, 23, 20, 22, 22, 22, 23, 22, 22, 23,
    26, 26, 20, 19, 22, 23, 22, 25, 26, 26, 26, 27, 27, 26, 24, 25,
    19, 21, 26, 27, 27, 26, 27, 24, 21, 21, 26, 26, 28, 27, 27, 27,
    20, 24, 20, 21, 22, 21, 21, 23, 22, 22, 25, 25, 24, 24, 26, 23,
    26, 27, 26, 26, 27, 27, 27, 27, 27, 28, 27, 27, 27, 27, 27, 26,
};

/// The longest code in the table, in bits.
const MAX_CODE_BITS = 30;

/// CODES regrouped by length: entries `bits_start[n]..bits_start[n + 1]` of `codes`
/// and `syms` are the codes exactly `n` bits long. Decode knows the length it has
/// collected, so it compares only against that one bucket.
const Index = struct {
    codes: [256]u32,
    syms: [256]u8,
    bits_start: [MAX_CODE_BITS + 2]usize,
};

const INDEX: Index = blk: {
    var counts: [MAX_CODE_BITS + 1]usize = @splat(0);
    for (BITS) |len| counts[len] += 1;

    var bits_start: [MAX_CODE_BITS + 2]usize = undefined;
    bits_start[0] = 0;
    for (0..MAX_CODE_BITS + 1) |len| bits_start[len + 1] = bits_start[len] + counts[len];

    var sorted_codes: [256]u32 = undefined;
    var sorted_syms: [256]u8 = undefined;
    var cursor = bits_start;
    for (CODES, BITS, 0..) |code, len, sym| {
        sorted_codes[cursor[len]] = code;
        sorted_syms[cursor[len]] = @intCast(sym);
        cursor[len] += 1;
    }

    break :blk .{
        .codes = sorted_codes,
        .syms = sorted_syms,
        .bits_start = bits_start,
    };
};

// --------------------------------------------------------- //
// Public:

/// Decode a Huffman string (RFC 7541 Appendix B, 5.2) into `out`.
///
/// Note:
/// - The trailing padding must be at most 7 bits, all ones (the EOS prefix).
///   Anything else is a decoding error.
///
/// Param:
/// out - []u8 (receives the decoded bytes)
/// input - []const u8 (the Huffman bytes)
///
/// Return:
/// - ?usize (the decoded length, null on a full `out`, a bad code, or bad padding)
pub fn decode(out: []u8, input: []const u8) ?usize {
    var acc: u32 = 0;
    var nbits: u8 = 0;
    var out_len: usize = 0;

    for (input) |byte| {
        var bit: u4 = 8;
        while (bit > 0) {
            bit -= 1;
            acc = (acc << 1) | ((byte >> @intCast(bit)) & 1);
            nbits += 1;
            if (nbits > MAX_CODE_BITS) return null;

            const start = INDEX.bits_start[nbits];
            const end = INDEX.bits_start[nbits + 1];
            const hit = std.mem.indexOfScalar(u32, INDEX.codes[start..end], acc) orelse continue;
            if (out_len >= out.len) return null;

            out[out_len] = INDEX.syms[start + hit];
            out_len += 1;
            acc = 0;
            nbits = 0;
        }
    }

    if (nbits > 7) return null;

    const ones = (@as(u32, 1) << @intCast(nbits)) - 1;
    if (acc != ones) return null;

    return out_len;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testHex(comptime text: []const u8) [text.len / 2]u8 {
    const bytes = comptime blk: {
        var buf: [text.len / 2]u8 = undefined;
        _ = std.fmt.hexToBytes(&buf, text) catch |err| switch (err) {
            error.InvalidCharacter,
            error.InvalidLength,
            error.NoSpaceLeft,
            => @compileError("malformed test hex"),
        };

        break :blk buf;
    };

    return bytes;
}

/// Encode one symbol, padded with ones to a byte boundary.
fn testEncodeSymbol(sym: usize, out: *[8]u8) []const u8 {
    out.* = @splat(0xff);
    var bit_pos: usize = 0;
    var left = BITS[sym];
    while (left > 0) {
        left -= 1;
        const bit: u1 = @truncate(CODES[sym] >> @intCast(left));
        const mask = @as(u8, 1) << @intCast(7 - bit_pos % 8);
        if (bit == 1) out[bit_pos / 8] |= mask else out[bit_pos / 8] &= ~mask;
        bit_pos += 1;
    }

    return out[0 .. (bit_pos + 7) / 8];
}

test "zix http3 h3 qpack: huffman, decodes the RFC 7541 C.4 sample" {
    var out: [64]u8 = undefined;
    const len = decode(&out, &testHex("f1e3c2e5f23a6ba0ab90f4ff")).?;

    try std.testing.expectEqualStrings("www.example.com", out[0..len]);
}

test "zix http3 h3 qpack: huffman, decodes a path with digits and symbols" {
    var out: [64]u8 = undefined;
    const len = decode(&out, &testHex("6231a0b41aa28bfc1c0207c470085f")).?;

    try std.testing.expectEqualStrings("/baseline2?a=20&b=22", out[0..len]);
}

test "zix http3 h3 qpack: huffman, every symbol round trips" {
    for (0..256) |sym| {
        var bytes: [8]u8 = undefined;
        var out: [1]u8 = undefined;
        const len = decode(&out, testEncodeSymbol(sym, &bytes)).?;

        try std.testing.expectEqual(@as(usize, 1), len);
        try std.testing.expectEqual(@as(u8, @intCast(sym)), out[0]);
    }
}

test "zix http3 h3 qpack: huffman, an empty input decodes to nothing" {
    var out: [4]u8 = undefined;

    try std.testing.expectEqual(@as(usize, 0), decode(&out, "").?);
}

test "zix http3 h3 qpack: huffman, a full output is null" {
    var out: [3]u8 = undefined;

    try std.testing.expect(decode(&out, &testHex("f1e3c2e5f23a6ba0ab90f4ff")) == null);
}

test "zix http3 h3 qpack: huffman, zero padding is null" {
    var out: [8]u8 = undefined;

    try std.testing.expect(decode(&out, &testHex("f1e3c2e5f23a6ba0ab90f400")) == null);
}

test "zix http3 h3 qpack: huffman, padding past 7 bits is null" {
    var out: [64]u8 = undefined;

    try std.testing.expect(decode(&out, &testHex("f1e3c2e5f23a6ba0ab90f4ffff")) == null);
}

test "zix http3 h3 qpack: huffman, the EOS code is null" {
    var out: [8]u8 = undefined;

    try std.testing.expect(decode(&out, &testHex("ffffffff")) == null);
}

