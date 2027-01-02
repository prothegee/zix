//! ZIX Webrtc sctp reassembly
//!
//! ### file: src/zix/udp/webrtc/sctp/reassembly.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! SCTP reassembly and delivery (RFC 9260 6.5, 6.6, 6.9).
//!
//! ### note:
//!
//! - Delivery is strictly in TSN order, and that is what makes ordered streams work with no
//!   per-stream bookkeeping: a sender assigns increasing stream sequence numbers in increasing
//!   TSN order, so in-order TSNs are in-order stream sequences. An unordered chunk takes the
//!   same path and is simply not held up by a stream sequence it does not have.
//! - Without the interleaving extension (RFC 8260, not implemented) a sender may only fragment
//!   one message at a time, so exactly one message is ever under assembly. A fragment that
//!   arrives while another message is open is a protocol violation, not a second buffer.
//! - A chunk that does not fit the pending limits is refused with
//!   `Error.ZixWebrtc_SctpReassembly_NoSpace`, and the caller must then NOT acknowledge that
//!   TSN. Dropping a chunk is legal and the sender retransmits. Acknowledging one that was
//!   dropped is not: the sender would never send it again.
//! - The payload of a returned message is borrowed and stays valid only until the next call.
//!   Copy it if it has to outlive that.
//! - This needs an allocator that actually reclaims. Chunks are freed as they are delivered, so
//!   an arena that never frees would grow for the life of the association.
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

/// Ceilings that keep one peer from making this endpoint hold memory forever.
pub const Limits = @import("reassembly/Limits.zig");

/// One complete user message.
pub const Message = @import("reassembly/Message.zig");

/// One chunk held until the TSNs in front of it arrive.
pub const Pending = @import("reassembly/Pending.zig");

/// What is known about the message currently being assembled.
pub const Partial = @import("reassembly/Partial.zig");

/// Holds out-of-order chunks and hands back finished messages.
pub const Reassembler = @import("reassembly/Reassembler.zig");

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: reassembly, a new reassembler has no message" {
    var reassembler = Reassembler.init(std.testing.allocator, .{}, 100);
    defer reassembler.deinit();

    try std.testing.expect((try reassembler.next()) == null);
}

test "zix webrtc sctp: reassembly, a zero chunk ceiling refuses a chunk" {
    var reassembler = Reassembler.init(std.testing.allocator, .{ .max_pending_chunks = 0 }, 100);
    defer reassembler.deinit();

    try std.testing.expectError(error.ZixWebrtc_SctpReassembly_NoSpace, reassembler.accept(.{
        .tsn = 101,
        .stream_identifier = 0,
        .stream_sequence = 0,
        .payload_protocol = 51,
        .payload = "x",
    }));
}

