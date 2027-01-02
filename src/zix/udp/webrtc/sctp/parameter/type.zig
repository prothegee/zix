//! ZIX Webrtc sctp parameter type
//!
//! ### file: src/zix/udp/webrtc/sctp/parameter/type.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Parameter types this build knows.
//!
//! ### note:
//!
//! - Non-exhaustive. An unknown type is still represented, because what happens next is decided
//!   from its number, see `unknownAction`.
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
const Iterator = @import("Iterator.zig");
const parameter = @import("../parameter.zig");

// --------------------------------------------------------- //
// Public:

/// Parameter types this build knows.
///
/// Note:
/// - Non-exhaustive. An unknown type is still represented, because what happens next is decided
///   from its number, see `unknownAction`.
pub const Type = enum(u16) {
    /// Opaque blob echoed back in a HEARTBEAT ACK (RFC 9260 3.3.5).
    HEARTBEAT_INFO = 0x0001,
    /// Forbidden under DTLS, recognised so it is ignored quietly (RFC 8261 6.1).
    IPV4_ADDRESS = 0x0005,
    /// Forbidden under DTLS, recognised so it is ignored quietly (RFC 8261 6.1).
    IPV6_ADDRESS = 0x0006,
    /// The signed blob an INIT ACK hands out and a COOKIE ECHO hands back (RFC 9260 3.3.3.1).
    STATE_COOKIE = 0x0007,
    /// Reports back the parameters the sender did not understand (RFC 9260 3.2.2).
    UNRECOGNIZED_PARAMETER = 0x0008,
    /// Asks for a longer cookie lifetime (RFC 9260 3.3.2.1).
    COOKIE_PRESERVATIVE = 0x0009,
    HOST_NAME_ADDRESS = 0x000B,
    /// Forbidden under DTLS, recognised so it is ignored quietly (RFC 8261 6.1).
    SUPPORTED_ADDRESS_TYPES = 0x000C,
    /// RFC 6525 4.1, the request that closes a data channel.
    OUTGOING_SSN_RESET = 0x000D,
    /// RFC 6525 4.2.
    INCOMING_SSN_RESET = 0x000E,
    /// RFC 6525 4.3.
    SSN_TSN_RESET = 0x000F,
    /// RFC 6525 4.4, the answer to any of the three requests above.
    RECONFIG_RESPONSE = 0x0010,
    /// RFC 6525 4.5.
    ADD_OUTGOING_STREAMS = 0x0011,
    /// RFC 6525 4.6.
    ADD_INCOMING_STREAMS = 0x0012,
    /// Lists the chunk types the sender supports, which is how RE-CONFIG is advertised
    /// (RFC 5061 4.2.7).
    SUPPORTED_EXTENSIONS = 0x8008,
    /// Announces that the sender handles FORWARD TSN (RFC 3758 3.1).
    FORWARD_TSN_SUPPORTED = 0xC000,
    _,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: parameter write, a value round trips through the iterator" {
    var buf: [32]u8 = undefined;
    const written = try parameter.write(&buf, .STATE_COOKIE, "cookie-bytes");

    try std.testing.expectEqual(@as(usize, 16), written.len);
    try std.testing.expectEqual(@as(u16, 16), std.mem.readInt(u16, written[2..4], .big));

    try parameter.validate(written);

    var iterator = Iterator{ .region = written };
    const item = iterator.next().?;

    try std.testing.expectEqual(Type.STATE_COOKIE, item.kind);
    try std.testing.expectEqualStrings("cookie-bytes", item.value);
    try std.testing.expect(iterator.next() == null);
}

