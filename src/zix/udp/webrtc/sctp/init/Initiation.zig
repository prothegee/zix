//! ZIX Webrtc sctp init Initiation
//!
//! ### file: src/zix/udp/webrtc/sctp/init/Initiation.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A parsed INIT or INIT ACK body, borrowing the chunk value it was read from.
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
const Fixed = @import("Fixed.zig");
const chunk = @import("../chunk.zig");
const parameter = @import("../parameter.zig");

// --------------------------------------------------------- //
// Fields:

fixed: Fixed,
/// The whole parameter region after the fixed fields.
parameters: []const u8,
/// How much of that region may be read, see parameter.readableLen.
readable_len: usize,

const Self = @This();

// --------------------------------------------------------- //
// Public:

/// The parameters a receiver is allowed to act on.
///
/// Return:
/// - []const u8
pub fn readable(self: Self) []const u8 {
    return self.parameters[0..self.readable_len];
}

/// The state cookie, present in an INIT ACK and never in an INIT.
///
/// Return:
/// - ?[]const u8
pub fn stateCookie(self: Self) ?[]const u8 {
    const found = parameter.find(self.readable(), .STATE_COOKIE) orelse return null;

    return found.value;
}

/// Whether the sender announced partial reliability (RFC 3758 3.1).
///
/// Return:
/// - bool
pub fn supportsForwardTsn(self: Self) bool {
    return parameter.find(self.readable(), .FORWARD_TSN_SUPPORTED) != null;
}

/// Whether the sender listed a chunk type in SUPPORTED-EXTENSIONS (RFC 5061 4.2.7).
///
/// Param:
/// kind - chunk.Type
///
/// Return:
/// - bool
pub fn supportsChunk(self: Self, kind: chunk.Type) bool {
    const found = parameter.find(self.readable(), .SUPPORTED_EXTENSIONS) orelse return false;

    return std.mem.indexOfScalar(u8, found.value, @backingInt(kind)) != null;
}

/// Whether the sender can reset streams, which is how a data channel closes (RFC 6525).
///
/// Return:
/// - bool
pub fn supportsReconfig(self: Self) bool {
    return self.supportsChunk(.RE_CONFIG);
}

/// Unknown parameters the sender asked to have reported back.
///
/// Param:
/// out - []parameter.Parameter (caller storage)
///
/// Return:
/// - []parameter.Parameter, a prefix of `out`
pub fn reportable(self: Self, out: []parameter.Parameter) []parameter.Parameter {
    return parameter.collectReportable(self.parameters, out);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

/// SUPPORTED-EXTENSIONS naming RE-CONFIG, then FORWARD-TSN-SUPPORTED.
const TEST_PARAMETERS = [_]u8{ 0x80, 0x08, 0, 5, 130, 0, 0, 0, 0xC0, 0, 0, 4 };

fn testInitiation(parameters: []const u8, readable_len: usize) Self {
    return .{
        .fixed = .{
            .initiate_tag = 1,
            .advertised_rwnd = 65536,
            .outbound_streams = 1,
            .inbound_streams = 1,
            .initial_tsn = 1,
        },
        .parameters = parameters,
        .readable_len = readable_len,
    };
}

test "zix webrtc sctp: Initiation, both extensions are found" {
    const initiation = testInitiation(&TEST_PARAMETERS, TEST_PARAMETERS.len);

    try std.testing.expect(initiation.supportsReconfig());
    try std.testing.expect(initiation.supportsForwardTsn());
    try std.testing.expect(!initiation.supportsChunk(.PAD));
}

test "zix webrtc sctp: Initiation, a parameter past readable_len is not seen" {
    const initiation = testInitiation(&TEST_PARAMETERS, 8);

    try std.testing.expect(initiation.supportsReconfig());
    try std.testing.expect(!initiation.supportsForwardTsn());
}

test "zix webrtc sctp: Initiation, no parameter means no cookie and no extension" {
    const initiation = testInitiation("", 0);

    try std.testing.expect(initiation.stateCookie() == null);
    try std.testing.expect(!initiation.supportsReconfig());
}

