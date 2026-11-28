//! ZIX Http3 quic TransportParams
//!
//! ### file: src/zix/udp/http3/quic/TransportParams.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The client transport parameters the response path needs (RFC 9000 18.2): the
//! flow control limits, the ACK delay exponent, and the largest UDP payload.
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

/// Connection send limit, initial_max_data (0x04). Absent means no credit.
initial_max_data: u64 = 0,
/// Send limit of the request stream the server replies on, the client's
/// initial_max_stream_data_bidi_local (0x05). Absent means no credit.
initial_max_stream_data_bidi_local: u64 = 0,
/// The ACK Delay divisor exponent (0x0a), 3 when absent, clamped to 20.
ack_delay_exponent: u6 = 3,
/// The largest UDP payload the client accepts (0x03), 65527 when absent, at
/// least 1200.
max_udp_payload_size: u64 = 65527,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 quic: TransportParams, defaults follow RFC 9000 18.2" {
    const params: Self = .{};

    try std.testing.expectEqual(@as(u64, 0), params.initial_max_data);
    try std.testing.expectEqual(@as(u64, 0), params.initial_max_stream_data_bidi_local);
    try std.testing.expectEqual(@as(u6, 3), params.ack_delay_exponent);
    try std.testing.expectEqual(@as(u64, 65527), params.max_udp_payload_size);
}

