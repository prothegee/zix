//! ZIX Webrtc media srtp key SessionKeys
//!
//! ### file: src/zix/udp/webrtc/media/srtp_key/SessionKeys.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The three values one direction of one protocol runs on.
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
const cipher = @import("../srtp_cipher.zig");
const srtp_key = @import("../srtp_key.zig");

// --------------------------------------------------------- //
// Fields:

/// Fed to the counter mode cipher.
cipher_key: [cipher.KEY_LEN]u8,
/// Seeds every counter block for this stream.
cipher_salt: [cipher.SALT_LEN]u8,
/// Fed to HMAC-SHA1.
auth_key: [srtp_key.AUTH_KEY_LEN]u8,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc media: SessionKeys, one direction derives 50 bytes" {
    const keys: Self = .{
        .cipher_key = @splat(1),
        .cipher_salt = @splat(2),
        .auth_key = @splat(3),
    };

    try std.testing.expectEqual(
        @as(usize, 50),
        keys.cipher_key.len + keys.cipher_salt.len + keys.auth_key.len,
    );
}

test "zix webrtc media: SessionKeys, rtp and rtcp never share a key" {
    const master_key: [srtp_key.MASTER_KEY_LEN]u8 = @splat(7);
    const master_salt: [srtp_key.MASTER_SALT_LEN]u8 = @splat(8);
    const media: Self = srtp_key.rtpKeys(master_key, master_salt);
    const control: Self = srtp_key.rtcpKeys(master_key, master_salt);

    try std.testing.expect(!std.mem.eql(u8, &media.cipher_key, &control.cipher_key));
    try std.testing.expect(!std.mem.eql(u8, &media.auth_key, &control.auth_key));
}

