//! ZIX Webrtc sdp fingerprint function
//!
//! ### file: src/zix/udp/webrtc/sdp/fingerprint/function.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The hash functions RFC 8122 5 lists that this endpoint implements.
//!
//! ### note:
//!
//! - MD5 and MD2 are in the registry and are not here. Both are broken for this use, and a peer
//!   offering only those is a peer whose certificate cannot be pinned.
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
const fingerprint = @import("../fingerprint.zig");

// --------------------------------------------------------- //
// Public:

/// The hash functions RFC 8122 5 lists that this endpoint implements.
///
/// Note:
/// - MD5 and MD2 are in the registry and are not here. Both are broken for this use, and a peer
///   offering only those is a peer whose certificate cannot be pinned.
pub const Function = enum {
    SHA_1,
    SHA_224,
    SHA_256,
    SHA_384,
    SHA_512,

    /// The name as it goes out.
    ///
    /// Return:
    /// - []const u8
    pub fn name(self: Function) []const u8 {
        return switch (self) {
            .SHA_1 => "sha-1",
            .SHA_224 => "sha-224",
            .SHA_256 => "sha-256",
            .SHA_384 => "sha-384",
            .SHA_512 => "sha-512",
        };
    }

    /// How many bytes the digest takes.
    ///
    /// Return:
    /// - usize
    pub fn digestLen(self: Function) usize {
        return switch (self) {
            .SHA_1 => 20,
            .SHA_224 => 28,
            .SHA_256 => 32,
            .SHA_384 => 48,
            .SHA_512 => 64,
        };
    }
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const sample_value: []const u8 =
    "sha-256 6B:8B:F0:65:5F:78:E2:51:3B:AC:6F:F3:3F:46:1B:35:" ++
    "DC:B8:5F:64:1A:24:C2:43:F0:A1:58:D0:A1:2C:19:08";

test "zix webrtc sdp: fingerprint read, the JSEP sample reads back byte for byte" {
    const parsed = try fingerprint.read(sample_value);

    try std.testing.expectEqual(Function.SHA_256, parsed.function);
    try std.testing.expectEqual(@as(usize, 32), parsed.len);
    try std.testing.expectEqual(@as(u8, 0x6B), parsed.digest[0]);
    try std.testing.expectEqual(@as(u8, 0x8B), parsed.digest[1]);
    try std.testing.expectEqual(@as(u8, 0x08), parsed.digest[31]);
}

test "zix webrtc sdp: fingerprint read, the function name is taken in either case" {
    var upper: [fingerprint.MAX_VALUE_LEN]u8 = undefined;
    @memcpy(upper[0..sample_value.len], sample_value);
    upper[0] = 'S';
    upper[1] = 'H';
    upper[2] = 'A';

    const parsed = try fingerprint.read(upper[0..sample_value.len]);

    // The RFC 8841 and RFC 8842 examples write it upper case and browsers write it lower, so
    // one spelling working and the other not would fail against half of what is out there.
    try std.testing.expectEqual(Function.SHA_256, parsed.function);
}

test "zix webrtc sdp: fingerprint read, lower case hex is taken" {
    const parsed = try fingerprint.read(
        "sha-1 ab:cd:ef:01:23:45:67:89:ab:cd:ef:01:23:45:67:89:ab:cd:ef:01",
    );

    try std.testing.expectEqual(Function.SHA_1, parsed.function);
    try std.testing.expectEqual(@as(u8, 0xAB), parsed.digest[0]);
    try std.testing.expectEqual(@as(u8, 0x01), parsed.digest[19]);
}

test "zix webrtc sdp: fingerprint functionFor, the five implemented names resolve" {
    try std.testing.expectEqual(Function.SHA_1, try fingerprint.functionFor("sha-1"));
    try std.testing.expectEqual(Function.SHA_224, try fingerprint.functionFor("SHA-224"));
    try std.testing.expectEqual(Function.SHA_256, try fingerprint.functionFor("sha-256"));
    try std.testing.expectEqual(Function.SHA_384, try fingerprint.functionFor("Sha-384"));
    try std.testing.expectEqual(Function.SHA_512, try fingerprint.functionFor("sha-512"));
}

