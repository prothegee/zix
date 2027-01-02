//! ZIX Webrtc media srtp key label
//!
//! ### file: src/zix/udp/webrtc/media/srtp_key/label.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Which of the six values is being derived (RFC 3711 4.3.1, 4.3.2).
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
const srtp_key = @import("../srtp_key.zig");

// --------------------------------------------------------- //
// Public:

/// Which of the six values is being derived (RFC 3711 4.3.1, 4.3.2).
pub const Label = enum(u8) {
    /// SRTP cipher key.
    RTP_ENCRYPTION = 0x00,
    /// SRTP authentication key.
    RTP_AUTHENTICATION = 0x01,
    /// SRTP session salt.
    RTP_SALT = 0x02,
    /// SRTCP cipher key.
    RTCP_ENCRYPTION = 0x03,
    /// SRTCP authentication key.
    RTCP_AUTHENTICATION = 0x04,
    /// SRTCP session salt.
    RTCP_SALT = 0x05,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

/// The master key from the RFC 3711 B.3 vector.
const VECTOR_MASTER_KEY: [srtp_key.MASTER_KEY_LEN]u8 = .{
    0xE1, 0xF9, 0x7A, 0x0D, 0x3E, 0x01, 0x8B, 0xE0,
    0xD6, 0x4F, 0xA3, 0x2C, 0x06, 0xDE, 0x41, 0x39,
};

/// The master salt from the same vector.
const VECTOR_MASTER_SALT: [srtp_key.MASTER_SALT_LEN]u8 = .{
    0x0E, 0xC6, 0x75, 0xAD, 0x49, 0x8A, 0xFE,
    0xEB, 0xB6, 0x96, 0x0B, 0x3A, 0xAB, 0xE6,
};

test "zix webrtc media: srtp key derive, the label lands at byte seven of the salt" {
    // The vector's own intermediate value: label 0x02 turns salt byte 7 from 0xEB into 0xE9.
    var salted = VECTOR_MASTER_SALT;
    salted[srtp_key.LABEL_AT] ^= @backingInt(Label.RTP_SALT);

    try std.testing.expectEqual(@as(u8, 0xE9), salted[srtp_key.LABEL_AT]);
    try std.testing.expectEqual(@as(u8, 0x0E), salted[0]);
    try std.testing.expectEqual(@as(u8, 0xE6), salted[srtp_key.MASTER_SALT_LEN - 1]);
}

test "zix webrtc media: srtp key derive, every label gives different material" {
    const labels = [_]Label{
        .RTP_ENCRYPTION,  .RTP_AUTHENTICATION,  .RTP_SALT,
        .RTCP_ENCRYPTION, .RTCP_AUTHENTICATION, .RTCP_SALT,
    };

    var seen: [labels.len][16]u8 = undefined;

    for (labels, 0..) |label, index| {
        try srtp_key.derive(&seen[index], VECTOR_MASTER_KEY, VECTOR_MASTER_SALT, label);
    }

    for (0..labels.len) |first| {
        for (first + 1..labels.len) |second| {
            try std.testing.expect(!std.mem.eql(u8, &seen[first], &seen[second]));
        }
    }
}

