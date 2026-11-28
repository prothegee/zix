//! ZIX fix checksum
//!
//! ### file: src/zix/tcp/fix/checksum.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! FIX CheckSum (tag 10): compute the byte sum mod 256 and verify a received
//! message against it.
//!
//! ### note:
//!
//! The sum covers every byte from the start of the message through the SOH in
//! front of tag 10.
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
const parser = @import("parser.zig");

// --------------------------------------------------------- //
// Private:

/// Bytes of "10=" after the SOH that parser.trailerStart points at.
const TRAILER_TAG_LEN: usize = 4;

// --------------------------------------------------------- //
// Public:

/// Sum of every byte in buf, mod 256.
///
/// Param:
/// buf - []const u8 (bytes to sum)
///
/// Return:
/// - u8 (the checksum)
pub fn computeChecksum(buf: []const u8) u8 {
    var sum: u8 = 0;
    for (buf) |byte| sum +%= byte;

    return sum;
}

/// Whether the CheckSum field of raw matches its bytes.
///
/// Param:
/// raw - []const u8 (one complete message)
///
/// Return:
/// - true when tag 10 holds the checksum of the bytes before it
/// - false when it differs, is missing, unterminated, or not a number
pub fn verifyChecksum(raw: []const u8) bool {
    const start = parser.trailerStart(raw) orelse return false;
    const value_start = start + TRAILER_TAG_LEN;
    const end = std.mem.indexOfScalarPos(u8, raw, value_start, wire.SOH) orelse return false;

    const expected = std.fmt.parseInt(u8, raw[value_start..end], 10) catch |err| switch (err) {
        error.Overflow,
        error.InvalidCharacter,
        => return false,
    };

    return computeChecksum(raw[0 .. start + 1]) == expected;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix fix: checksum, empty buffer is 0" {
    try std.testing.expectEqual(@as(u8, 0), computeChecksum(""));
}

test "zix fix: checksum, sum wraps at 256" {
    const buf: [256]u8 = @splat(0x01);

    try std.testing.expectEqual(@as(u8, 0), computeChecksum(&buf));
}

test "zix fix: checksum, known value" {
    try std.testing.expectEqual(@as(u8, 31), computeChecksum("8=FIX.4.2\x01"));
}

test "zix fix: checksum, verify accepts a matching tag 10" {
    const head = "8=FIX.4.2\x01";

    try std.testing.expect(verifyChecksum(head ++ "10=031\x01"));
}

test "zix fix: checksum, verify accepts a value without leading zeros" {
    try std.testing.expect(verifyChecksum("8=FIX.4.2\x0110=31\x01"));
}

test "zix fix: checksum, verify rejects a wrong value" {
    try std.testing.expect(!verifyChecksum("8=FIX.4.2\x0110=032\x01"));
}

test "zix fix: checksum, verify rejects a missing tag 10" {
    try std.testing.expect(!verifyChecksum("8=FIX.4.2\x0135=0\x01"));
}

test "zix fix: checksum, verify rejects an unterminated tag 10" {
    try std.testing.expect(!verifyChecksum("8=FIX.4.2\x0110=031"));
}

test "zix fix: checksum, verify rejects a non-numeric value" {
    try std.testing.expect(!verifyChecksum("8=FIX.4.2\x0110=abc\x01"));
}

test "zix fix: checksum, verify rejects a value past 255" {
    try std.testing.expect(!verifyChecksum("8=FIX.4.2\x0110=287\x01"));
}

