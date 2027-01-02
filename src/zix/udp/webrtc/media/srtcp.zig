//! ZIX Webrtc media srtcp
//!
//! ### file: src/zix/udp/webrtc/media/srtcp.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! SRTCP packet protection (RFC 3711 3.4).
//!
//! ### note:
//!
//! - SRTCP carries its index in the packet, all 31 bits of it, so there is no guessing and no
//!   rollover counter. That is the single biggest difference from SRTP and it removes a whole
//!   class of desynchronisation.
//! - The encrypted portion starts at byte 8, after the first packet's common header and sender
//!   identifier. Those eight bytes stay readable so a receiver can find whose packet it is
//!   before it has decrypted anything.
//! - The authenticated portion covers the compound packet AND the flag-and-index word behind it,
//!   after encryption. Tagging before appending the index leaves the index unprotected, and an
//!   attacker who can change it can make a receiver decrypt with the wrong counter block.
//! - The tag length is not always the SRTP one. SRTP_AES128_CM_HMAC_SHA1_32 uses a 4-byte tag on
//!   media and a 10-byte tag here (RFC 5764 4.1.2), which is why this file reads its own number
//!   out of the profile table.
//! - The index must never repeat under one key, so it stops at 2^31 rather than wrapping. Past
//!   that the association has to be re-keyed, which is a decision above this file.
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
const srtp_auth = @import("srtp_auth.zig");

// --------------------------------------------------------- //
// Public:

/// Bytes the flag and index word takes.
pub const INDEX_LEN: usize = 4;

/// Where the encrypted portion starts (RFC 3711 3.4).
pub const ENCRYPTED_FROM: usize = 8;

/// The high bit of the index word, set when the payload is encrypted.
pub const ENCRYPTED_FLAG: u32 = 1 << 31;

/// The last index one key may use.
pub const MAX_INDEX: u32 = (1 << 31) - 1;

/// The most bytes protection adds to a packet.
pub const MAX_OVERHEAD: usize = INDEX_LEN + srtp_auth.LONG_TAG_LEN;

/// One direction of the control path.
pub const Session = @import("srtcp/Session.zig");

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc media: srtcp, the flag and the index fill one word" {
    try std.testing.expectEqual(@as(u32, std.math.maxInt(u32)), ENCRYPTED_FLAG | MAX_INDEX);
    try std.testing.expectEqual(@as(u32, 0), ENCRYPTED_FLAG & MAX_INDEX);
}

test "zix webrtc media: srtcp, MAX_OVERHEAD is the index and the long tag" {
    try std.testing.expectEqual(@as(usize, 14), MAX_OVERHEAD);
}

