//! ZIX Webrtc sctp init
//!
//! ### file: src/zix/udp/webrtc/sctp/init.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! SCTP initiation chunks, INIT and INIT ACK (RFC 9260 3.3.2, 3.3.3).
//!
//! ### note:
//!
//! - What separates the two chunks is which parameters are allowed, not the layout. An INIT ACK
//!   adds the state cookie and may report unrecognised parameters back, an INIT never carries a
//!   cookie.
//! - Under DTLS neither chunk carries addresses (RFC 8261 6.1), so the parameter list is short:
//!   the state cookie, the two extension flags, and whatever the peer sent that this build does
//!   not know.
//! - The two extension flags are asymmetric. Partial reliability is announced with its own
//!   parameter (FORWARD-TSN-SUPPORTED), while stream reset is announced by listing the RE-CONFIG
//!   chunk type inside SUPPORTED-EXTENSIONS. Both have to be sent to get a browser data channel
//!   that can close cleanly.
//! - The stream counts are a request, not a negotiation. Each side ends up using
//!   min(what it asked for, what the peer offered), which the association computes.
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
const parameter = @import("parameter.zig");

// --------------------------------------------------------- //
// Private:

/// Map a parameter error onto the same condition of this module.
fn parameterError(err: parameter.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_SctpParameter_BadLength => Error.ZixWebrtc_SctpInit_BadLength,
        error.ZixWebrtc_SctpParameter_NoSpace => Error.ZixWebrtc_SctpInit_NoSpace,
        error.ZixWebrtc_SctpParameter_Truncated => Error.ZixWebrtc_SctpInit_Truncated,
    };
}

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// A parameter length below the parameter header size.
    ZixWebrtc_SctpInit_BadLength,
    /// The output buffer cannot hold what was asked for.
    ZixWebrtc_SctpInit_NoSpace,
    /// The advertised receive window is below 1500.
    ZixWebrtc_SctpInit_SmallWindow,
    /// Fewer bytes than the fixed fields need, or a parameter running past the end.
    ZixWebrtc_SctpInit_Truncated,
    /// The initiate tag is zero, which RFC 9260 3.3.2 forbids.
    ZixWebrtc_SctpInit_ZeroInitiateTag,
    /// Either stream count is zero, which RFC 9260 3.3.2 forbids.
    ZixWebrtc_SctpInit_ZeroStreams,
};

/// Initiate tag, a_rwnd, outbound streams, inbound streams, initial TSN.
pub const FIXED_LEN: usize = 16;

/// Smallest receive window a peer is allowed to advertise (RFC 9260 3.3.2).
pub const MIN_ADVERTISED_RWND: u32 = 1500;

/// How many chunk types one SUPPORTED-EXTENSIONS parameter can announce. Two are in use here,
/// RE-CONFIG and FORWARD TSN, and the ceiling only exists to keep the list on the stack.
pub const MAX_SUPPORTED_EXTENSIONS: usize = 8;

/// The fixed fields, which are the same in INIT and INIT ACK.
pub const Fixed = @import("init/Fixed.zig");

/// A parsed INIT or INIT ACK body, borrowing the chunk value it was read from.
pub const Initiation = @import("init/Initiation.zig");

/// Builds an INIT or INIT ACK body into a caller buffer.
pub const Builder = @import("init/Builder.zig");

/// Read an INIT or INIT ACK body.
///
/// Note:
/// - The fixed-field rules are checked here because every one of them makes the association
///   impossible, and RFC 9260 3.3.2 answers each with a discard or an ABORT rather than with a
///   half-built association.
///
/// Param:
/// value - []const u8 (chunk value, so everything after the 4-byte chunk header)
///
/// Return:
/// - Initiation borrowing `value`
/// - Error.ZixWebrtc_SctpInit_Truncated, Error.ZixWebrtc_SctpInit_BadLength,
///   Error.ZixWebrtc_SctpInit_ZeroInitiateTag, Error.ZixWebrtc_SctpInit_SmallWindow,
///   Error.ZixWebrtc_SctpInit_ZeroStreams
pub fn read(value: []const u8) Error!Initiation {
    if (value.len < FIXED_LEN) return Error.ZixWebrtc_SctpInit_Truncated;

    const fixed: Fixed = .{
        .initiate_tag = std.mem.readInt(u32, value[0..4], .big),
        .advertised_rwnd = std.mem.readInt(u32, value[4..8], .big),
        .outbound_streams = std.mem.readInt(u16, value[8..10], .big),
        .inbound_streams = std.mem.readInt(u16, value[10..12], .big),
        .initial_tsn = std.mem.readInt(u32, value[12..16], .big),
    };

    if (fixed.initiate_tag == 0) return Error.ZixWebrtc_SctpInit_ZeroInitiateTag;
    if (fixed.advertised_rwnd < MIN_ADVERTISED_RWND) return Error.ZixWebrtc_SctpInit_SmallWindow;
    if (fixed.outbound_streams == 0 or
        fixed.inbound_streams == 0) return Error.ZixWebrtc_SctpInit_ZeroStreams;

    const region = value[FIXED_LEN..];
    parameter.validate(region) catch |err| return parameterError(err);

    return .{
        .fixed = fixed,
        .parameters = region,
        .readable_len = parameter.readableLen(region),
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: init read, a body shorter than the fixed fields errors" {
    const short: [15]u8 = @splat(0);

    try std.testing.expectError(error.ZixWebrtc_SctpInit_Truncated, read(&short));
}

