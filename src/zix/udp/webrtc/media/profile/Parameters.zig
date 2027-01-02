//! ZIX Webrtc media profile Parameters
//!
//! ### file: src/zix/udp/webrtc/media/profile/Parameters.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The byte lengths one profile fixes.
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
// Fields:

/// Session cipher key, the AES-CM key.
cipher_key_len: usize,
/// Session salt, which seeds the counter block.
cipher_salt_len: usize,
/// Session authentication key fed to HMAC-SHA1.
auth_key_len: usize,
/// Tag length on an SRTP packet.
rtp_tag_len: usize,
/// Tag length on an SRTCP packet, which is not always the same number.
rtcp_tag_len: usize,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// How many bytes one direction's key derivation produces.
///
/// Return:
/// - usize
pub fn sessionMaterialLen(self: Self) usize {
    return self.cipher_key_len + self.cipher_salt_len + self.auth_key_len;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc media: profile Parameters, sessionMaterialLen sums the three keys" {
    const parameters: Self = .{
        .cipher_key_len = 16,
        .cipher_salt_len = 14,
        .auth_key_len = 20,
        .rtp_tag_len = 4,
        .rtcp_tag_len = 10,
    };

    try std.testing.expectEqual(@as(usize, 50), parameters.sessionMaterialLen());
}

test "zix webrtc media: profile Parameters, a null cipher takes only the auth key" {
    const parameters: Self = .{
        .cipher_key_len = 0,
        .cipher_salt_len = 0,
        .auth_key_len = 20,
        .rtp_tag_len = 10,
        .rtcp_tag_len = 10,
    };

    try std.testing.expectEqual(@as(usize, 20), parameters.sessionMaterialLen());
}

