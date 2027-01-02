//! ZIX Webrtc sctp association Config
//!
//! ### file: src/zix/udp/webrtc/sctp/association/Config.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Setup for one association.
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
const association = @import("../association.zig");
const reassembly = @import("../reassembly.zig");
const rto_mod = @import("../rto.zig");
const send_queue = @import("../send_queue.zig");

// --------------------------------------------------------- //
// Fields:

local_port: u16 = association.DATA_CHANNEL_PORT,
remote_port: u16 = association.DATA_CHANNEL_PORT,
/// How many outbound streams to ask for.
outbound_streams: u16 = 128,
/// How many inbound streams to accept.
inbound_streams: u16 = 128,
/// Receive buffer this endpoint dedicates to the association.
advertised_rwnd: u32 = 128 * 1024,
/// Largest SCTP packet that fits the path, DTLS overhead already taken off.
path_max_bytes: usize = 1200,
rto: rto_mod.Config = .{},
reassembly_limits: reassembly.Limits = .{},
send_limits: send_queue.Limits = .{},

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: association Config, both ports default to the data channel port" {
    const config: Self = .{};

    try std.testing.expectEqual(association.DATA_CHANNEL_PORT, config.local_port);
    try std.testing.expectEqual(config.local_port, config.remote_port);
}

test "zix webrtc sctp: association Config, the receive window is above the protocol minimum" {
    const initiation = @import("../init.zig");
    const config: Self = .{};

    try std.testing.expect(config.advertised_rwnd >= initiation.MIN_ADVERTISED_RWND);
}

