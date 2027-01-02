//! ZIX Webrtc sdp fingerprint Fingerprint
//!
//! ### file: src/zix/udp/webrtc/sdp/fingerprint/Fingerprint.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One certificate fingerprint, owning its digest.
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
const Function = @import("function.zig").Function;
const fingerprint = @import("../fingerprint.zig");

// --------------------------------------------------------- //
// Fields:

function: Function,
digest: [fingerprint.MAX_DIGEST_LEN]u8,
/// How many of `digest` are filled.
len: usize,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// The digest alone.
///
/// Return:
/// - []const u8
pub fn bytes(self: *const Self) []const u8 {
    return self.digest[0..self.len];
}

/// Whether two fingerprints name the same certificate.
///
/// Note:
/// - Two fingerprints under different hash functions never match here, even for the same
///   certificate. Deciding that would mean hashing the certificate again, which is what
///   `compute` is for.
///
/// Param:
/// other - *const Fingerprint
///
/// Return:
/// - bool
pub fn matches(self: *const Self, other: *const Self) bool {
    if (self.function != other.function) return false;

    return std.mem.eql(u8, self.bytes(), other.bytes());
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testFingerprint(function: Function, byte: u8, len: usize) Self {
    return .{
        .function = function,
        .digest = @splat(byte),
        .len = len,
    };
}

test "zix webrtc sdp: Fingerprint, bytes is the filled part" {
    try std.testing.expectEqual(@as(usize, 32), testFingerprint(.SHA_256, 1, 32).bytes().len);
}

test "zix webrtc sdp: Fingerprint, equal digests match" {
    const first = testFingerprint(.SHA_256, 1, 32);
    const second = testFingerprint(.SHA_256, 1, 32);

    try std.testing.expect(first.matches(&second));
}

test "zix webrtc sdp: Fingerprint, another digest or another function does not match" {
    const first = testFingerprint(.SHA_256, 1, 32);
    const other_digest = testFingerprint(.SHA_256, 2, 32);
    const other_function = testFingerprint(.SHA_384, 1, 32);

    try std.testing.expect(!first.matches(&other_digest));
    try std.testing.expect(!first.matches(&other_function));
}

