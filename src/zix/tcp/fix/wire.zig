//! ZIX fix wire
//!
//! ### file: src/zix/tcp/fix/wire.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! FIX wire constants shared by the parser, the builder, and the session
//! loops.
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
// Public:

/// Field delimiter.
pub const SOH: u8 = 0x01;

/// BeginString (tag 8) of every built message.
pub const VERSION: []const u8 = "FIX.4.2";

/// Max fields parsed from one message.
pub const MAX_FIELDS: usize = 64;

/// Max bytes of one built message.
pub const MAX_MSG_SIZE: usize = 8192;

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix fix: wire, SOH is 0x01" {
    try std.testing.expectEqual(@as(u8, 0x01), SOH);
}

test "zix fix: wire, VERSION is FIX.4.2" {
    try std.testing.expectEqualStrings("FIX.4.2", VERSION);
}

test "zix fix: wire, MAX_FIELDS is 64" {
    try std.testing.expectEqual(@as(usize, 64), MAX_FIELDS);
}

test "zix fix: wire, MAX_MSG_SIZE is 8192" {
    try std.testing.expectEqual(@as(usize, 8192), MAX_MSG_SIZE);
}

