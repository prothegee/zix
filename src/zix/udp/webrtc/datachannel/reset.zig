//! ZIX Webrtc datachannel reset
//!
//! ### file: src/zix/udp/webrtc/datachannel/reset.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! WebRTC data channel stream reset driver (RFC 6525 5, RFC 8831 6.7).
//!
//! ### note:
//!
//! - Exactly one request may be outstanding at a time (RFC 6525 5.1.1). A second one is refused
//!   here rather than queued, because the layer above already knows which channels are waiting
//!   to close and can ask again on its next turn.
//! - One request names one stream. The wire form allows a list and this reader accepts one,
//!   since a peer may batch. Sending one at a time keeps the outstanding request tied to a
//!   single channel, which is what makes an answer unambiguous.
//! - A RE-CONFIG chunk is not carried by a TSN, so it can overtake DATA chunks that are still
//!   being retransmitted. That is why RFC 6525 5.2.2 E2 exists: a reset whose Sender's Last
//!   Assigned TSN is ahead of what has arrived is held, answered "In progress", and performed
//!   once the gap closes. Without that hold, closing a channel drops the last message sent on
//!   it.
//! - A repeat of a request already answered gets the same answer again and is not performed
//!   twice (RFC 6525 5.2.1). A retransmitted request looks exactly like a new one otherwise.
//! - An Incoming SSN Reset request is answered "Denied". RFC 8831 6.7 closes a channel by
//!   resetting the sender's own outgoing stream, so a peer asking this endpoint to reset its
//!   outgoing stream is not part of a data channel close, and a clear refusal is better than a
//!   partial implementation of a path nothing here takes.
//! - An SSN/TSN reset is not answered at all. Performing one means rewinding both TSN counters
//!   mid-association, which nothing in this stack can do, and there is no reader for it here.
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

/// Room for one request or one answer, which is a single parameter naming at most one stream.
pub const MAX_VALUE_BYTES: usize = 64;

/// How many streams a held request can name. A batching peer past this is refused rather than
/// half-performed.
pub const MAX_DEFERRED_STREAMS: usize = 8;

/// The answer to a request this endpoint sent.
pub const Completed = @import("reset/Completed.zig");

/// What one arriving RE-CONFIG chunk turned out to be.
pub const Handled = @import("reset/Handled.zig");

/// A held request that has now been performed.
pub const Release = @import("reset/Release.zig");

/// A request held until the data in front of it arrives (RFC 6525 5.2.2 E2).
pub const Deferred = @import("reset/Deferred.zig");

/// The last request answered, so a retransmission of it gets the same answer.
pub const Answered = @import("reset/Answered.zig");

/// Drives stream resets over one association.
pub const Driver = @import("reset/Driver.zig");

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const reconfig = @import("../sctp/reconfig.zig");

test "zix webrtc datachannel: reset, MAX_VALUE_BYTES holds a request that names one stream" {
    var buf: [MAX_VALUE_BYTES]u8 = undefined;
    const written = try reconfig.writeOutgoingReset(&buf, .{
        .request_sequence = 1,
        .response_sequence = 0,
        .last_assigned_tsn = 0,
    }, &.{1});

    try std.testing.expect(written.len <= MAX_VALUE_BYTES);
}

test "zix webrtc datachannel: reset, a held request can name more than one stream" {
    try std.testing.expect(MAX_DEFERRED_STREAMS > 1);
}

