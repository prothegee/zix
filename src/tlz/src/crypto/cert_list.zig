//! TLZ crypto cert_list
//!
//! ### file: src/tlz/src/crypto/cert_list.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Walks certificates stored back to back as DER, the form a loaded chain keeps
//! its intermediates in.
//!
//! ### note:
//!
//! Each certificate is one DER SEQUENCE that carries its own length, so the list
//! needs no table of offsets.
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
const der_guard = @import("der_guard.zig");

// --------------------------------------------------------- //
// Public:

/// The most certificate bytes one server identity holds: the end-entity plus its
/// intermediates. The handshake flight buffers are sized for it.
pub const MAX_CHAIN_DER: usize = 8192;

/// The next certificate of the list.
///
/// Param:
/// list - []const u8 (certificates back to back)
/// pos - *usize (where to read, moved past the certificate)
///
/// Return:
/// - ?[]const u8 (one certificate DER, null at the end or on a malformed length)
pub fn next(list: []const u8, pos: *usize) ?[]const u8 {
    if (pos.* >= list.len) return null;

    const element = der_guard.readElement(list, pos.*, list.len) orelse return null;
    const start = pos.*;
    pos.* = element.slice.end;

    return list[start..element.slice.end];
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "tlz crypto: cert_list, next walks every certificate" {
    const list = [_]u8{ 0x30, 0x01, 0xaa, 0x30, 0x02, 0xbb, 0xcc };
    var pos: usize = 0;

    try std.testing.expectEqualSlices(u8, list[0..3], next(&list, &pos).?);
    try std.testing.expectEqualSlices(u8, list[3..], next(&list, &pos).?);
    try std.testing.expect(next(&list, &pos) == null);
}

test "tlz crypto: cert_list, an empty list has no certificate" {
    var pos: usize = 0;

    try std.testing.expect(next("", &pos) == null);
}

test "tlz crypto: cert_list, a length past the list ends the walk" {
    const list = [_]u8{ 0x30, 0x05, 0xaa };
    var pos: usize = 0;

    try std.testing.expect(next(&list, &pos) == null);
}

