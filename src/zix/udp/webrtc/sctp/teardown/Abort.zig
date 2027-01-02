//! ZIX Webrtc sctp teardown Abort
//!
//! ### file: src/zix/udp/webrtc/sctp/teardown/Abort.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A parsed ABORT chunk, borrowing the bytes it was read from.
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
const error_cause = @import("../error_cause.zig");

// --------------------------------------------------------- //
// Fields:

/// Whether the sender reflected the verification tag instead of using the expected one.
reflected: bool,
/// The cause region, which may be empty.
causes: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// The first cause, for reporting why the peer gave up.
///
/// Return:
/// - ?error_cause.Cause
pub fn firstCause(self: Self) ?error_cause.Cause {
    var iterator = error_cause.Iterator.begin(self.causes);

    return iterator.next();
}

/// Whether a given cause is present.
///
/// Param:
/// code - error_cause.Code
///
/// Return:
/// - bool
pub fn hasCause(self: Self, code: error_cause.Code) bool {
    return error_cause.find(self.causes, code) != null;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: Abort, firstCause reads the region" {
    const abort: Self = .{
        .reflected = false,
        .causes = &.{ 0, 12, 0, 4 },
    };

    try std.testing.expectEqual(
        error_cause.Code.USER_INITIATED_ABORT,
        abort.firstCause().?.code,
    );
    try std.testing.expect(abort.hasCause(.USER_INITIATED_ABORT));
    try std.testing.expect(!abort.hasCause(.STALE_COOKIE));
}

test "zix webrtc sctp: Abort, an empty region has no cause" {
    const abort: Self = .{
        .reflected = true,
        .causes = "",
    };

    try std.testing.expect(abort.firstCause() == null);
}

