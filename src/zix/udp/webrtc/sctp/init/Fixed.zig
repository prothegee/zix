//! ZIX Webrtc sctp init Fixed
//!
//! ### file: src/zix/udp/webrtc/sctp/init/Fixed.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The fixed fields, which are the same in INIT and INIT ACK.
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
// Fields:

/// What the peer must put in the verification tag of every packet it sends back. Never zero.
initiate_tag: u32,
/// Receive buffer the sender has dedicated to this association, in bytes.
advertised_rwnd: u32,
/// How many outbound streams the sender wants.
outbound_streams: u16,
/// How many inbound streams the sender will accept.
inbound_streams: u16,
/// First TSN the sender will use.
initial_tsn: u32,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const initiation = @import("../init.zig");

test "zix webrtc sctp: init Fixed, keeps the two stream counts apart" {
    const fixed: Self = .{
        .initiate_tag = 1,
        .advertised_rwnd = initiation.MIN_ADVERTISED_RWND,
        .outbound_streams = 10,
        .inbound_streams = 20,
        .initial_tsn = 1,
    };

    try std.testing.expect(fixed.outbound_streams != fixed.inbound_streams);
}

test "zix webrtc sctp: init Fixed, a window one below the minimum is refused on write" {
    var buf: [64]u8 = undefined;

    try std.testing.expectError(
        error.ZixWebrtc_SctpInitBuilder_SmallWindow,
        initiation.Builder.begin(&buf, .{
            .initiate_tag = 1,
            .advertised_rwnd = initiation.MIN_ADVERTISED_RWND - 1,
            .outbound_streams = 1,
            .inbound_streams = 1,
            .initial_tsn = 1,
        }),
    );
}

