//! ZIX Webrtc ice candidate
//!
//! ### file: src/zix/udp/webrtc/ice/candidate.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! ICE candidate model (RFC 8445 4.1.1 / 5.1.1 / 5.1.2).
//!
//! ### note:
//!
//! - An ice-lite agent has host candidates and nothing else (RFC 8445 4.2). It sits on an
//!   address it already knows, so there is nothing to gather: no STUN server to ask, no relay to
//!   allocate, and no reflexive address to discover.
//! - The text form, the `a=candidate` line, is not here. It is written by the session
//!   description alongside every other address in the offer, and that is where the address
//!   formatting belongs.
//! - The base of a candidate is the local address packets actually leave from. For a host
//!   candidate the base is the candidate itself, which is why `host` sets both.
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

/// What `writeFoundation` can raise.
pub const WriteError = error{
    /// A buffer handed in is too small for what had to go in it.
    ZixWebrtc_IceCandidate_NoSpace,
};

pub const Error = WriteError;

/// Highest type preference RFC 8445 5.1.2.2 allows. The field is 8 bits but 127 is reserved.
pub const MAX_TYPE_PREFERENCE: u8 = 126;

/// Local preference to use when a peer has exactly one address to offer (RFC 8445 5.1.2.1).
pub const SINGLE_ADDRESS_PREFERENCE: u16 = 65535;

/// Longest foundation string RFC 8445 15.1 allows.
pub const MAX_FOUNDATION_LEN: usize = 32;

/// One transport address a peer offers.
pub const Candidate = @import("candidate/Candidate.zig");

/// How a candidate was learned, which is what its type preference is drawn from.
pub const Type = @import("candidate/type.zig").Type;

/// Transport a candidate runs over. WebRTC data channels and media are UDP, TCP candidates exist
/// for the cases where UDP is blocked outright (RFC 6544).
pub const Transport = @import("candidate/transport.zig").Transport;

/// Which stream of a media description a candidate serves (RFC 8445 4.1.1.1). A data channel and
/// a media stream with RTP and RTCP multiplexed both use component 1 alone.
pub const Component = @import("candidate/component.zig").Component;

/// Candidate priority (RFC 8445 5.1.2.1).
///
/// Note:
/// - The formula is `(2^24) * type preference + (2^8) * local preference + (256 - component)`,
///   which packs the three into one 32-bit number that sorts the way ICE wants: type dominates,
///   then the peer's own preference between its addresses, then the component.
/// - Both peers compute pair priorities from these, so a candidate whose priority is computed
///   differently on each side makes the two check orders disagree.
///
/// Param:
/// kind - Type
/// local_preference - u16
/// component - Component
///
/// Return:
/// - u32
pub fn priorityOf(kind: Type, local_preference: u16, component: Component) u32 {
    const type_part: u32 = @as(u32, kind.preference()) << 24;
    const local_part: u32 = @as(u32, local_preference) << 8;
    // Widened first: the component id is a u8, and 256 does not fit one.
    const component_part: u32 = 256 - @as(u32, @backingInt(component));

    return type_part + local_part + component_part;
}

/// Write a candidate's foundation (RFC 8445 5.1.1.3).
///
/// Note:
/// - The foundation is an opaque identifier, not a value with meaning. All ICE asks is that two
///   candidates share it when they have the same type, base address, and transport, and differ
///   otherwise. A hash over exactly those three fields satisfies that by construction.
/// - The STUN or TURN server a candidate came from is part of the rule in RFC 8445, and is left
///   out here because an ice-lite agent has host candidates only, which never have one.
///
/// Param:
/// out - []u8 (destination, MAX_FOUNDATION_LEN is always enough)
/// candidate - Candidate
///
/// Return:
/// - []const u8 (the foundation, borrowing out)
/// - Error.ZixWebrtc_IceCandidate_NoSpace when out is too small
pub fn writeFoundation(out: []u8, candidate: Candidate) WriteError![]const u8 {
    var hash = std.hash.Fnv1a_32.init();
    hash.update(&.{@backingInt(candidate.kind)});
    hash.update(&.{@backingInt(candidate.transport)});

    switch (candidate.base) {
        .ip4 => |addr| {
            hash.update(&.{1});
            hash.update(&addr.bytes);
        },
        .ip6 => |addr| {
            hash.update(&.{2});
            hash.update(&addr.bytes);
        },
    }

    var digits: [10]u8 = undefined;
    const text = std.fmt.bufPrint(&digits, "{d}", .{hash.final()}) catch |err| switch (err) {
        // A u32 is at most 10 digits.
        error.NoSpaceLeft => unreachable,
    };

    if (text.len > out.len) return WriteError.ZixWebrtc_IceCandidate_NoSpace;

    @memcpy(out[0..text.len], text);

    return out[0..text.len];
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc ice: candidate priority, the RFC 8445 formula for a single-address host" {
    const priority = priorityOf(.HOST, SINGLE_ADDRESS_PREFERENCE, .RTP);

    // (2^24 * 126) + (2^8 * 65535) + (256 - 1)
    try std.testing.expectEqual(@as(u32, 2113929216 + 16776960 + 255), priority);
    try std.testing.expectEqual(@as(u32, 2130706431), priority);
}

test "zix webrtc ice: candidate priority, type dominates local preference dominates component" {
    const host_lowest = priorityOf(.HOST, 0, .RTCP);
    const reflexive_highest = priorityOf(.SERVER_REFLEXIVE, SINGLE_ADDRESS_PREFERENCE, .RTP);
    try std.testing.expect(host_lowest > reflexive_highest);

    const preferred_address = priorityOf(.HOST, 100, .RTCP);
    const other_address = priorityOf(.HOST, 99, .RTP);
    try std.testing.expect(preferred_address > other_address);

    // Component is the last tiebreak, so RTP edges out RTCP on an otherwise identical candidate.
    try std.testing.expect(priorityOf(.HOST, 100, .RTP) > priorityOf(.HOST, 100, .RTCP));
}

test "zix webrtc ice: candidate priority, the highest possible value still fits 32 bits" {
    const highest = priorityOf(.HOST, SINGLE_ADDRESS_PREFERENCE, .RTP);
    try std.testing.expect(highest < std.math.maxInt(u32));

    // A relayed candidate loses the whole top byte, which is the point of the type preference.
    try std.testing.expect(priorityOf(.RELAYED, SINGLE_ADDRESS_PREFERENCE, .RTP) < (1 << 24));
}

