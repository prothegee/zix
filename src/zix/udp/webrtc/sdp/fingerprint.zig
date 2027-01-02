//! ZIX Webrtc sdp fingerprint
//!
//! ### file: src/zix/udp/webrtc/sdp/fingerprint.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! SDP certificate fingerprint (RFC 8122 5, RFC 8842 6).
//!
//! ### note:
//!
//! - This is what makes a self-signed certificate safe to use. Neither side checks a certificate
//!   chain. Instead the signaling channel carries the hash, and the certificate that shows up in
//!   the DTLS handshake has to hash to it (RFC 8842 6). A handshake that completes against a
//!   certificate whose hash was never checked is a handshake with whoever got there first.
//! - The hash function name is compared without case. RFC 8122 5 registers it lower case and
//!   browsers send it that way, while the RFC 8841 and RFC 8842 examples write it upper case, so
//!   both spellings are on the wire already.
//! - The hex digits are read in either case and written upper, which is the case RFC 8122 5
//!   grammar uses.
//! - The digest is copied into a fixed buffer rather than borrowed. A fingerprint outlives the
//!   description it was read from: it is checked against a certificate that arrives later.
//! - Comparison is a plain byte compare. A certificate hash is public, sent in the clear over
//!   the signaling channel, so there is no secret here for a timing difference to leak.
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

/// One hex digit, in either case.
fn hexDigit(character: u8) Error!u8 {
    return switch (character) {
        '0'...'9' => character - '0',
        'a'...'f' => character - 'a' + 10,
        'A'...'F' => character - 'A' + 10,
        else => Error.ZixWebrtc_SdpFingerprint_BadDigest,
    };
}

// --------------------------------------------------------- //
// Public:

/// What `write` can raise.
pub const WriteError = error{
    /// A buffer handed in is too small for what had to go in it.
    ZixWebrtc_SdpFingerprint_NoSpace,
};

pub const Error = error{
    /// Hex that is not pairs separated by colons, or a length the function does not produce.
    ZixWebrtc_SdpFingerprint_BadDigest,
    /// A value without a hash function name and a digest.
    ZixWebrtc_SdpFingerprint_Malformed,
    /// A hash function this endpoint does not implement.
    ZixWebrtc_SdpFingerprint_UnsupportedFunction,
};

/// The longest digest any listed function produces.
pub const MAX_DIGEST_LEN: usize = 64;

/// The longest attribute value this writes, being the longest name, a space, and the hex form.
pub const MAX_VALUE_LEN: usize = 8 + 1 + MAX_DIGEST_LEN * 3 - 1;

/// What separates the hex pairs.
pub const SEPARATOR: u8 = ':';

/// The attribute name this lives under.
pub const ATTRIBUTE: []const u8 = "fingerprint";

/// One certificate fingerprint, owning its digest.
pub const Fingerprint = @import("fingerprint/Fingerprint.zig");

/// The hash functions RFC 8122 5 lists that this endpoint implements.
pub const Function = @import("fingerprint/function.zig").Function;

/// Read an `a=fingerprint` attribute value.
///
/// Param:
/// value - []const u8 (everything after `fingerprint:`, such as "sha-256 AB:CD:...")
///
/// Return:
/// - Fingerprint, owning a copy of the digest
/// - Error.ZixWebrtc_SdpFingerprint_Malformed if the name or the digest is missing
/// - Error.ZixWebrtc_SdpFingerprint_UnsupportedFunction
/// - Error.ZixWebrtc_SdpFingerprint_BadDigest if the hex is not pairs, or is the wrong length
///   for the function
pub fn read(value: []const u8) Error!Fingerprint {
    var fields = std.mem.tokenizeScalar(u8, value, ' ');

    const function_name = fields.next() orelse return Error.ZixWebrtc_SdpFingerprint_Malformed;
    const hex = fields.next() orelse return Error.ZixWebrtc_SdpFingerprint_Malformed;
    const function = try functionFor(function_name);

    var parsed: Fingerprint = .{
        .function = function,
        .digest = @splat(0),
        .len = 0,
    };

    var pairs = std.mem.splitScalar(u8, hex, SEPARATOR);
    while (pairs.next()) |pair| {
        if (pair.len != 2) return Error.ZixWebrtc_SdpFingerprint_BadDigest;
        if (parsed.len >= MAX_DIGEST_LEN) return Error.ZixWebrtc_SdpFingerprint_BadDigest;

        parsed.digest[parsed.len] = ((try hexDigit(pair[0])) << 4) | (try hexDigit(pair[1]));
        parsed.len += 1;
    }

    if (parsed.len != function.digestLen()) return Error.ZixWebrtc_SdpFingerprint_BadDigest;

    return parsed;
}

/// Write an `a=fingerprint` attribute value.
///
/// Param:
/// out - []u8 (at least MAX_VALUE_LEN)
/// value - *const Fingerprint
///
/// Return:
/// - []const u8, the value alone, with no attribute name
/// - Error.ZixWebrtc_SdpFingerprint_NoSpace
pub fn write(out: []u8, value: *const Fingerprint) WriteError![]const u8 {
    const alphabet = "0123456789ABCDEF";
    const function_name = value.function.name();
    const total = function_name.len + 1 + value.len * 3 - 1;

    if (value.len == 0) return WriteError.ZixWebrtc_SdpFingerprint_NoSpace;
    if (out.len < total) return WriteError.ZixWebrtc_SdpFingerprint_NoSpace;

    @memcpy(out[0..function_name.len], function_name);
    out[function_name.len] = ' ';

    var at = function_name.len + 1;
    for (value.bytes(), 0..) |byte, index| {
        if (index != 0) {
            out[at] = SEPARATOR;
            at += 1;
        }

        out[at] = alphabet[byte >> 4];
        out[at + 1] = alphabet[byte & 0x0F];
        at += 2;
    }

    return out[0..total];
}

/// Hash a certificate the way RFC 8122 5 asks for.
///
/// Note:
/// - The input is the certificate as DER, which is exactly the bytes a DTLS Certificate message
///   carries. Hashing a PEM-armoured copy gives a different answer and matches nothing.
///
/// Param:
/// certificate_der - []const u8 (one certificate, DER encoded)
/// function - Function
///
/// Return:
/// - Fingerprint
pub fn compute(certificate_der: []const u8, function: Function) Fingerprint {
    var value: Fingerprint = .{
        .function = function,
        .digest = @splat(0),
        .len = function.digestLen(),
    };

    switch (function) {
        .SHA_1 => std.crypto.hash.Sha1.hash(certificate_der, value.digest[0..20], .{}),
        .SHA_224 => std.crypto.hash.sha2.Sha224.hash(certificate_der, value.digest[0..28], .{}),
        .SHA_256 => std.crypto.hash.sha2.Sha256.hash(certificate_der, value.digest[0..32], .{}),
        .SHA_384 => std.crypto.hash.sha2.Sha384.hash(certificate_der, value.digest[0..48], .{}),
        .SHA_512 => std.crypto.hash.sha2.Sha512.hash(certificate_der, value.digest[0..64], .{}),
    }

    return value;
}

/// The function a name stands for, whatever case it came in.
///
/// Param:
/// text - []const u8
///
/// Return:
/// - Function
/// - Error.ZixWebrtc_SdpFingerprint_UnsupportedFunction
pub fn functionFor(text: []const u8) Error!Function {
    if (std.ascii.eqlIgnoreCase(text, "sha-1")) return .SHA_1;
    if (std.ascii.eqlIgnoreCase(text, "sha-224")) return .SHA_224;
    if (std.ascii.eqlIgnoreCase(text, "sha-256")) return .SHA_256;
    if (std.ascii.eqlIgnoreCase(text, "sha-384")) return .SHA_384;
    if (std.ascii.eqlIgnoreCase(text, "sha-512")) return .SHA_512;

    return Error.ZixWebrtc_SdpFingerprint_UnsupportedFunction;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const sample_value: []const u8 =
    "sha-256 6B:8B:F0:65:5F:78:E2:51:3B:AC:6F:F3:3F:46:1B:35:" ++
    "DC:B8:5F:64:1A:24:C2:43:F0:A1:58:D0:A1:2C:19:08";

test "zix webrtc sdp: fingerprint read, a missing field is refused" {
    try std.testing.expectError(error.ZixWebrtc_SdpFingerprint_Malformed, read("sha-256"));
    try std.testing.expectError(error.ZixWebrtc_SdpFingerprint_Malformed, read(""));
}

test "zix webrtc sdp: fingerprint read, an unlisted function is refused" {
    try std.testing.expectError(
        error.ZixWebrtc_SdpFingerprint_UnsupportedFunction,
        read("md5 AB:CD"),
    );
    try std.testing.expectError(
        error.ZixWebrtc_SdpFingerprint_UnsupportedFunction,
        read("sha3-256 AB:CD"),
    );
}

test "zix webrtc sdp: fingerprint read, a digest of the wrong length is refused" {
    try std.testing.expectError(
        error.ZixWebrtc_SdpFingerprint_BadDigest,
        read("sha-256 AB:CD:EF"),
    );
    try std.testing.expectError(
        error.ZixWebrtc_SdpFingerprint_BadDigest,
        read("sha-1 " ++ sample_value[8..]),
    );
}

test "zix webrtc sdp: fingerprint read, hex that is not pairs is refused" {
    try std.testing.expectError(error.ZixWebrtc_SdpFingerprint_BadDigest, read("sha-1 A:CD:EF"));
    try std.testing.expectError(error.ZixWebrtc_SdpFingerprint_BadDigest, read("sha-1 ABCDEF"));
}

test "zix webrtc sdp: fingerprint read, a digit that is not hex is refused" {
    try std.testing.expectError(
        error.ZixWebrtc_SdpFingerprint_BadDigest,
        read("sha-1 GG:CD:EF"),
    );
}

test "zix webrtc sdp: fingerprint write, the hex goes out upper case" {
    const parsed = try read("sha-1 ab:cd:ef:01:23:45:67:89:ab:cd:ef:01:23:45:67:89:ab:cd:ef:01");

    var buf: [MAX_VALUE_LEN]u8 = undefined;
    const written = try write(&buf, &parsed);

    try std.testing.expectEqualStrings(
        "sha-1 AB:CD:EF:01:23:45:67:89:AB:CD:EF:01:23:45:67:89:AB:CD:EF:01",
        written,
    );
}

test "zix webrtc sdp: fingerprint write, what was written reads back the same" {
    const parsed = try read(sample_value);

    var buf: [MAX_VALUE_LEN]u8 = undefined;
    const written = try write(&buf, &parsed);
    const again = try read(written);

    try std.testing.expect(parsed.matches(&again));
    try std.testing.expectEqualStrings(sample_value, written);
}

test "zix webrtc sdp: fingerprint write, a short buffer errors" {
    const parsed = try read(sample_value);

    var buf: [16]u8 = undefined;

    try std.testing.expectError(error.ZixWebrtc_SdpFingerprint_NoSpace, write(&buf, &parsed));
}

test "zix webrtc sdp: fingerprint compute, the digest is the one the hash gives" {
    const certificate = "not really a certificate, but a fixed run of bytes";
    const computed = compute(certificate, .SHA_256);

    var expected: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(certificate, &expected, .{});

    try std.testing.expectEqualSlices(u8, &expected, computed.bytes());
    try std.testing.expectEqual(@as(usize, 32), computed.len);
}

test "zix webrtc sdp: fingerprint compute, each function fills its own length" {
    const certificate = "fixed";

    try std.testing.expectEqual(@as(usize, 20), compute(certificate, .SHA_1).len);
    try std.testing.expectEqual(@as(usize, 28), compute(certificate, .SHA_224).len);
    try std.testing.expectEqual(@as(usize, 32), compute(certificate, .SHA_256).len);
    try std.testing.expectEqual(@as(usize, 48), compute(certificate, .SHA_384).len);
    try std.testing.expectEqual(@as(usize, 64), compute(certificate, .SHA_512).len);
}

test "zix webrtc sdp: fingerprint compute, a written digest reads back as the same one" {
    const computed = compute("a certificate", .SHA_256);

    var buf: [MAX_VALUE_LEN]u8 = undefined;
    const parsed = try read(try write(&buf, &computed));

    try std.testing.expect(computed.matches(&parsed));
}

test "zix webrtc sdp: fingerprint matches, one different byte is a different certificate" {
    const first = compute("a certificate", .SHA_256);
    const second = compute("a certificatf", .SHA_256);

    try std.testing.expect(!first.matches(&second));
}

test "zix webrtc sdp: fingerprint matches, the same bytes under two functions do not match" {
    const under_sha1 = compute("a certificate", .SHA_1);
    const under_sha256 = compute("a certificate", .SHA_256);

    try std.testing.expect(!under_sha1.matches(&under_sha256));
}

