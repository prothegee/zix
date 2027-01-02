//! ZIX Webrtc ice credentials
//!
//! ### file: src/zix/udp/webrtc/ice/credentials.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! ICE short-term credentials (RFC 8445 5.3 / 7.1.2).
//!
//! ### note:
//!
//! - The USERNAME on a check reads `<destination ufrag>:<source ufrag>` (RFC 8445 7.1.2), so the
//!   first half is the ufrag of the peer being asked and the second is the ufrag of the peer
//!   asking. Reading it the other way round rejects every legitimate check, and the two halves
//!   look alike, which is why they are named for direction rather than for local and remote.
//! - Credentials are per session, not per candidate. One ufrag and password cover every check on
//!   every pair in that session, and they change on an ICE restart.
//! - Generating them needs entropy, and sourcing entropy is the caller's job. `fillIceChars`
//!   maps caller-supplied bytes onto the allowed alphabet, which keeps this file free of any
//!   platform call and identical on every target.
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

/// The ice-char alphabet (RFC 8445 15.4). 64 characters, so a byte maps onto it with no bias.
const ICE_CHARS: []const u8 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// A character outside the ice-char set (RFC 8445 15.4).
    ZixWebrtc_IceCredentials_BadCharacter,
    /// A USERNAME with no colon between the two fragments.
    ZixWebrtc_IceCredentials_MissingSeparator,
    /// A buffer handed in is too small for what had to go in it.
    ZixWebrtc_IceCredentials_NoSpace,
    /// A fragment or password past its largest length.
    ZixWebrtc_IceCredentials_TooLong,
    /// A fragment or password below its smallest length.
    ZixWebrtc_IceCredentials_TooShort,
};

/// Shortest username fragment RFC 8445 5.3 allows. The floor exists because the ufrag has to
/// carry at least 24 bits of randomness.
pub const MIN_UFRAG_LEN: usize = 4;

/// Longest username fragment RFC 8445 5.3 allows.
pub const MAX_UFRAG_LEN: usize = 256;

/// Shortest password RFC 8445 5.3 allows, the length that carries 128 bits of randomness.
pub const MIN_PASSWORD_LEN: usize = 22;

/// Longest password RFC 8445 5.3 allows.
pub const MAX_PASSWORD_LEN: usize = 256;

/// Byte that separates the two ufrags inside a USERNAME attribute (RFC 8445 7.1.2).
pub const USERNAME_SEPARATOR: u8 = ':';

/// Longest USERNAME a check can carry: two ufrags at their maximum plus the separator.
pub const MAX_USERNAME_LEN: usize = MAX_UFRAG_LEN * 2 + 1;

/// One peer's session credentials.
pub const Credentials = @import("credentials/Credentials.zig");

/// The two halves of a USERNAME attribute, named for the direction the check travels.
pub const Username = @import("credentials/Username.zig");

/// Split a USERNAME attribute value into its two ufrags (RFC 8445 7.1.2).
///
/// Note:
/// - Splits at the first separator. A ufrag cannot contain one, since `:` is not an ice-char, so
///   a second separator means the value is malformed and both halves are checked for it.
/// - The halves are only bounds-checked here, not compared. Which ufrags are expected is the
///   responder's business.
///
/// Param:
/// username - []const u8 (the USERNAME attribute value, padding excluded)
///
/// Return:
/// - Username (borrowing username)
/// - Error when the separator is missing, or either half is not a usable ufrag
pub fn splitUsername(username: []const u8) Error!Username {
    if (username.len > MAX_USERNAME_LEN) return Error.ZixWebrtc_IceCredentials_TooLong;

    const separator = std.mem.indexOfScalar(
        u8,
        username,
        USERNAME_SEPARATOR,
    ) orelse return Error.ZixWebrtc_IceCredentials_MissingSeparator;
    const parts: Username = .{
        .destination_ufrag = username[0..separator],
        .source_ufrag = username[separator + 1 ..],
    };

    try validateIceString(parts.destination_ufrag, MIN_UFRAG_LEN, MAX_UFRAG_LEN);
    try validateIceString(parts.source_ufrag, MIN_UFRAG_LEN, MAX_UFRAG_LEN);

    return parts;
}

/// Build the USERNAME attribute value for a check (RFC 8445 7.1.2).
///
/// Param:
/// out - []u8 (destination, MAX_USERNAME_LEN is always enough)
/// destination_ufrag - []const u8 (ufrag of the peer being asked)
/// source_ufrag - []const u8 (ufrag of the peer asking)
///
/// Return:
/// - []const u8 (the value, borrowing out)
/// - Error.ZixWebrtc_IceCredentials_NoSpace when out is too small
pub fn writeUsername(
    out: []u8,
    destination_ufrag: []const u8,
    source_ufrag: []const u8,
) Error![]const u8 {
    const total = destination_ufrag.len + 1 + source_ufrag.len;

    if (total > out.len) return Error.ZixWebrtc_IceCredentials_NoSpace;

    @memcpy(out[0..destination_ufrag.len], destination_ufrag);
    out[destination_ufrag.len] = USERNAME_SEPARATOR;
    @memcpy(out[destination_ufrag.len + 1 ..][0..source_ufrag.len], source_ufrag);

    return out[0..total];
}

/// Turn caller-supplied entropy into a ufrag or password (RFC 8445 15.4).
///
/// Note:
/// - One byte of entropy per character, and the alphabet is 64 characters, so the mapping throws
///   away 2 bits per byte rather than biasing toward the first 16 characters the way a modulo of
///   a non-power-of-two alphabet would.
/// - The result is only as unpredictable as the entropy handed in. Passing a counter, a
///   timestamp, or anything else guessable produces a credential an attacker can reproduce.
///
/// Param:
/// dst - []u8 (filled completely, its length is the credential length)
/// entropy - []const u8 (at least dst.len unpredictable bytes)
///
/// Return:
/// - void
/// - Error.ZixWebrtc_IceCredentials_TooShort when entropy is smaller than dst
pub fn fillIceChars(dst: []u8, entropy: []const u8) Error!void {
    if (entropy.len < dst.len) return Error.ZixWebrtc_IceCredentials_TooShort;

    for (dst, entropy[0..dst.len]) |*char, byte| char.* = ICE_CHARS[byte % ICE_CHARS.len];
}

/// Whether a byte is an ice-char, the only characters a ufrag or password may contain.
pub fn isIceChar(byte: u8) bool {
    return switch (byte) {
        'A'...'Z', 'a'...'z', '0'...'9', '+', '/' => true,
        else => false,
    };
}

/// Length and alphabet check shared by the ufrag and the password.
pub fn validateIceString(text: []const u8, min_len: usize, max_len: usize) Error!void {
    if (text.len < min_len) return Error.ZixWebrtc_IceCredentials_TooShort;
    if (text.len > max_len) return Error.ZixWebrtc_IceCredentials_TooLong;

    for (text) |byte| {
        if (!isIceChar(byte)) return Error.ZixWebrtc_IceCredentials_BadCharacter;
    }
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc ice: username, a check names the destination first and the source second" {
    var buf: [MAX_USERNAME_LEN]u8 = undefined;
    const username = try writeUsername(&buf, "8hhY", "9uB6");

    try std.testing.expectEqualStrings("8hhY:9uB6", username);

    const parts = try splitUsername(username);
    try std.testing.expectEqualStrings("8hhY", parts.destination_ufrag);
    try std.testing.expectEqualStrings("9uB6", parts.source_ufrag);
}

test "zix webrtc ice: username split, a malformed value is rejected rather than half read" {
    try std.testing.expectError(
        error.ZixWebrtc_IceCredentials_MissingSeparator,
        splitUsername("8hhY9uB6"),
    );
    try std.testing.expectError(error.ZixWebrtc_IceCredentials_TooShort, splitUsername(":9uB6"));
    try std.testing.expectError(error.ZixWebrtc_IceCredentials_TooShort, splitUsername("8hhY:"));
    try std.testing.expectError(
        error.ZixWebrtc_IceCredentials_TooShort,
        splitUsername("8hhY:ab"),
    );
    try std.testing.expectError(
        error.ZixWebrtc_IceCredentials_MissingSeparator,
        splitUsername(""),
    );

    // A second separator lands inside the source half, where it is not an ice-char.
    try std.testing.expectError(
        error.ZixWebrtc_IceCredentials_BadCharacter,
        splitUsername("8hhY:9uB6:extra"),
    );
}

test "zix webrtc ice: username write, refuses to overflow the caller buffer" {
    var exact: [9]u8 = undefined;
    try std.testing.expectEqualStrings("8hhY:9uB6", try writeUsername(&exact, "8hhY", "9uB6"));

    var one_short: [8]u8 = undefined;
    try std.testing.expectError(
        error.ZixWebrtc_IceCredentials_NoSpace,
        writeUsername(&one_short, "8hhY", "9uB6"),
    );
}

test "zix webrtc ice: fill, too little entropy is an error and not a short credential" {
    var entropy: [4]u8 = @splat(0);

    var password: [MIN_PASSWORD_LEN]u8 = undefined;
    try std.testing.expectError(
        error.ZixWebrtc_IceCredentials_TooShort,
        fillIceChars(&password, &entropy),
    );
}

