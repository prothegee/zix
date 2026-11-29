//! ZIX Http3 serve ready
//!
//! ### file: src/zix/udp/http3/serve/ready.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! What one request stream frame means for the serve loop: serve it, hold it,
//! or refuse it as overloaded.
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
const DecodedRequest = @import("../h3/DecodedRequest.zig");
const PendingStream = @import("../h3/reassembly/PendingStream.zig");

// --------------------------------------------------------- //
// Public:

/// The outcome of respond.takeReadyRequest.
pub const Ready = union(enum) {
    /// Run the handler on this request.
    serve: DecodedRequest,
    /// Nothing to answer yet. Carries the slot holding the request, when there
    /// is one, so the loop can extend the client's stream credit.
    hold: ?*PendingStream,
    /// No slot left to assemble the request: answer 503. Carries the head that
    /// arrived, for the access record.
    overloaded: DecodedRequest,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 serve: ready, has the three outcomes" {
    try std.testing.expectEqual(@as(usize, 3), @typeInfo(Ready).@"union".field_names.len);
}

test "zix http3 serve: ready, a hold without a slot is null" {
    const outcome: Ready = .{
        .hold = null,
    };

    try std.testing.expect(outcome.hold == null);
}

