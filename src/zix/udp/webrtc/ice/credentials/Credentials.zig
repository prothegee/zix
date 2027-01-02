//! ZIX Webrtc ice credentials Credentials
//!
//! ### file: src/zix/udp/webrtc/ice/credentials/Credentials.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One peer's session credentials.
//!
//! ### note:
//!
//! - Borrows both strings, it copies nothing. They have to outlive the responder that holds
//!   them.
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
const credentials = @import("../credentials.zig");

// --------------------------------------------------------- //
// Fields:

ufrag: []const u8,
password: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// Map a credentials error onto the same condition of this module.
fn credentialsError(err: credentials.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_IceCredentials_BadCharacter => {
            return Error.ZixWebrtc_IceCredentialsRecord_BadCharacter;
        },
        error.ZixWebrtc_IceCredentials_MissingSeparator => {
            return Error.ZixWebrtc_IceCredentialsRecord_MissingSeparator;
        },
        error.ZixWebrtc_IceCredentials_NoSpace => Error.ZixWebrtc_IceCredentialsRecord_NoSpace,
        error.ZixWebrtc_IceCredentials_TooLong => Error.ZixWebrtc_IceCredentialsRecord_TooLong,
        error.ZixWebrtc_IceCredentials_TooShort => Error.ZixWebrtc_IceCredentialsRecord_TooShort,
    };
}

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// A character outside the ice-char set (RFC 8445 15.4).
    ZixWebrtc_IceCredentialsRecord_BadCharacter,
    /// A USERNAME with no colon between the two fragments.
    ZixWebrtc_IceCredentialsRecord_MissingSeparator,
    /// A buffer handed in is too small for what had to go in it.
    ZixWebrtc_IceCredentialsRecord_NoSpace,
    /// A fragment or password past its largest length.
    ZixWebrtc_IceCredentialsRecord_TooLong,
    /// A fragment or password below its smallest length.
    ZixWebrtc_IceCredentialsRecord_TooShort,
};

/// Check both halves against the lengths and alphabet RFC 8445 5.3 requires.
///
/// Note:
/// - Worth calling once on credentials that arrived from a peer, before they are used as a
///   MAC key or compared against a USERNAME. A password that is too short is a weak key, and
///   the length rule is the only signal available that the peer is not doing ICE properly.
///
/// Return:
/// - void
/// - Error when a length is out of range or a character is outside the alphabet
pub fn validate(self: Self) Error!void {
    credentials.validateIceString(
        self.ufrag,
        credentials.MIN_UFRAG_LEN,
        credentials.MAX_UFRAG_LEN,
    ) catch |err| return credentialsError(err);
    credentials.validateIceString(
        self.password,
        credentials.MIN_PASSWORD_LEN,
        credentials.MAX_PASSWORD_LEN,
    ) catch |err| return credentialsError(err);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const TEST_UFRAG: []const u8 = "8hhY";
const TEST_PASSWORD: []const u8 = "asd88fgpdd777uzjYhagZg";

test "zix webrtc ice: credentials validate, the RFC 8445 example passes" {
    const creds: Self = .{
        .ufrag = TEST_UFRAG,
        .password = TEST_PASSWORD,
    };
    try creds.validate();

    try std.testing.expectEqual(@as(usize, 4), TEST_UFRAG.len);
    try std.testing.expectEqual(@as(usize, 22), TEST_PASSWORD.len);
}

test "zix webrtc ice: credentials validate, a short ufrag or password is rejected" {
    const short_ufrag: Self = .{
        .ufrag = "abc",
        .password = TEST_PASSWORD,
    };
    try std.testing.expectError(
        error.ZixWebrtc_IceCredentialsRecord_TooShort,
        short_ufrag.validate(),
    );

    // One character below the floor fails, so the boundary is the documented one and not off by
    // one in either direction.
    const at_floor: Self = .{
        .ufrag = TEST_UFRAG,
        .password = TEST_PASSWORD[0..credentials.MIN_PASSWORD_LEN],
    };
    try at_floor.validate();

    const below_floor: Self = .{
        .ufrag = TEST_UFRAG,
        .password = TEST_PASSWORD[0 .. credentials.MIN_PASSWORD_LEN - 1],
    };
    try std.testing.expectError(
        error.ZixWebrtc_IceCredentialsRecord_TooShort,
        below_floor.validate(),
    );
}

test "zix webrtc ice: credentials validate, a character outside the alphabet is rejected" {
    // A password of the right length but carrying a byte no ice-char covers.
    var password: [credentials.MIN_PASSWORD_LEN]u8 = @splat('a');
    password[7] = '=';

    const creds: Self = .{
        .ufrag = TEST_UFRAG,
        .password = &password,
    };
    try std.testing.expectError(
        error.ZixWebrtc_IceCredentialsRecord_BadCharacter,
        creds.validate(),
    );

    const spaced: Self = .{
        .ufrag = "ab d",
        .password = TEST_PASSWORD,
    };
    try std.testing.expectError(
        error.ZixWebrtc_IceCredentialsRecord_BadCharacter,
        spaced.validate(),
    );

    // The separator is deliberately not an ice-char, which is what makes the split unambiguous.
    try std.testing.expect(!credentials.isIceChar(credentials.USERNAME_SEPARATOR));
    try std.testing.expect(credentials.isIceChar('+'));
    try std.testing.expect(credentials.isIceChar('/'));
}

test "zix webrtc ice: credentials validate, an over-long half is rejected" {
    var long: [credentials.MAX_UFRAG_LEN + 1]u8 = @splat('a');

    const creds: Self = .{
        .ufrag = &long,
        .password = TEST_PASSWORD,
    };
    try std.testing.expectError(error.ZixWebrtc_IceCredentialsRecord_TooLong, creds.validate());
}

test "zix webrtc ice: fill, entropy maps onto the alphabet and nothing else" {
    var entropy: [credentials.MIN_PASSWORD_LEN]u8 = undefined;
    for (&entropy, 0..) |*byte, i| byte.* = @intCast(i * 7 + 3);

    var password: [credentials.MIN_PASSWORD_LEN]u8 = undefined;
    try credentials.fillIceChars(&password, &entropy);

    const creds: Self = .{
        .ufrag = TEST_UFRAG,
        .password = &password,
    };
    try creds.validate();

    // Every one of the 256 byte values has to land on an ice-char, not just the ones tried
    // above.
    var every_byte: [256]u8 = undefined;
    for (&every_byte, 0..) |*byte, i| byte.* = @intCast(i);

    var mapped: [256]u8 = undefined;
    try credentials.fillIceChars(&mapped, &every_byte);

    for (mapped) |char| try std.testing.expect(credentials.isIceChar(char));
}

