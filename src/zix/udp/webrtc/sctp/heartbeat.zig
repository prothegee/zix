//! ZIX Webrtc sctp heartbeat
//!
//! ### file: src/zix/udp/webrtc/sctp/heartbeat.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! SCTP heartbeats, HEARTBEAT and HEARTBEAT ACK (RFC 9260 3.3.5, 3.3.6, 8.3).
//!
//! ### note:
//!
//! - The chunk value is one Heartbeat Info parameter (type 1), not a bare blob. The parameter
//!   header is part of the wire format even though there is only ever one of them.
//! - The responder must echo the parameter byte for byte and must not interpret it. Nothing here
//!   parses an incoming blob on the responder side, it just copies it back.
//! - Under DTLS an association is single-homed (RFC 8261 6.1), so heartbeats confirm liveness
//!   only. There is no second path to probe and no address to fail over to.
//! - A blob that does not decode as a probe is still a valid heartbeat. Only this endpoint's own
//!   acks carry this layout, and a peer is free to use any bytes it likes.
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
        error.ZixWebrtc_SctpParameter_BadLength => Error.ZixWebrtc_SctpHeartbeat_BadLength,
        error.ZixWebrtc_SctpParameter_NoSpace => Error.ZixWebrtc_SctpHeartbeat_NoSpace,
        error.ZixWebrtc_SctpParameter_Truncated => Error.ZixWebrtc_SctpHeartbeat_Truncated,
    };
}

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// A parameter length below the parameter header size.
    ZixWebrtc_SctpHeartbeat_BadLength,
    /// The chunk value does not hold a Heartbeat Info parameter.
    ZixWebrtc_SctpHeartbeat_MissingInfo,
    /// The output buffer is too small.
    ZixWebrtc_SctpHeartbeat_NoSpace,
    /// A parameter runs past the end of the chunk value.
    ZixWebrtc_SctpHeartbeat_Truncated,
};

/// Nonce and send time.
pub const PROBE_LEN: usize = 16;

/// Chunk value size for a probe: one parameter header plus the probe itself.
pub const PROBE_VALUE_LEN: usize = parameter.HEADER_LEN + PROBE_LEN;

/// What this endpoint puts in the blob it sends.
pub const Probe = @import("heartbeat/Probe.zig");

/// Read the blob out of a HEARTBEAT or HEARTBEAT ACK chunk.
///
/// Param:
/// value - []const u8 (chunk value)
///
/// Return:
/// - []const u8 borrowing `value`, the blob to echo or to decode
/// - Error.ZixWebrtc_SctpHeartbeat_MissingInfo if there is no Heartbeat Info parameter
/// - Error.ZixWebrtc_SctpHeartbeat_Truncated, Error.ZixWebrtc_SctpHeartbeat_BadLength if the
///   parameter region is malformed
pub fn readInfo(value: []const u8) Error![]const u8 {
    parameter.validate(value) catch |err| return parameterError(err);

    const found = parameter.find(
        value,
        .HEARTBEAT_INFO,
    ) orelse return Error.ZixWebrtc_SctpHeartbeat_MissingInfo;

    return found.value;
}

/// Build the chunk value carrying a blob.
///
/// Note:
/// - Used for both chunks. A HEARTBEAT ACK is the request's blob written back out, so the
///   responder passes what `readInfo` gave it straight into here.
///
/// Param:
/// out - []u8
/// info - []const u8 (opaque blob)
///
/// Return:
/// - []const u8 chunk value
/// - Error.ZixWebrtc_SctpHeartbeat_NoSpace, Error.ZixWebrtc_SctpHeartbeat_BadLength
pub fn writeInfo(out: []u8, info: []const u8) Error![]const u8 {
    return parameter.write(out, .HEARTBEAT_INFO, info) catch |err| parameterError(err);
}

/// Build the chunk value for a probe this endpoint will recognise coming back.
///
/// Param:
/// out - []u8 (at least PROBE_VALUE_LEN bytes)
/// probe - Probe
///
/// Return:
/// - []const u8 chunk value
/// - Error.ZixWebrtc_SctpHeartbeat_NoSpace
pub fn writeProbe(out: []u8, probe: Probe) Error![]const u8 {
    var blob: [PROBE_LEN]u8 = undefined;
    std.mem.writeInt(u64, blob[0..8], probe.nonce, .big);
    std.mem.writeInt(u64, blob[8..16], probe.sent_ms, .big);

    return writeInfo(out, &blob);
}

/// Decode a blob this endpoint sent, out of the ack that carried it back.
///
/// Note:
/// - Null for any blob that is not one of ours, which is not an error. A peer chooses its own
///   layout and this endpoint never sees the inside of it.
///
/// Param:
/// value - []const u8 (chunk value of a HEARTBEAT ACK)
///
/// Return:
/// - ?Probe
pub fn readProbe(value: []const u8) ?Probe {
    const blob = readInfo(value) catch |err| switch (err) {
        else => return null,
    };

    if (blob.len != PROBE_LEN) return null;

    return .{
        .nonce = std.mem.readInt(u64, blob[0..8], .big),
        .sent_ms = std.mem.readInt(u64, blob[8..16], .big),
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: heartbeat probe, a different nonce is a different blob" {
    var first_buf: [PROBE_VALUE_LEN]u8 = undefined;
    var second_buf: [PROBE_VALUE_LEN]u8 = undefined;

    const first = try writeProbe(&first_buf, .{
        .nonce = 1,
        .sent_ms = 4_000,
    });
    const second = try writeProbe(&second_buf, .{
        .nonce = 2,
        .sent_ms = 4_000,
    });

    try std.testing.expect(!std.mem.eql(u8, first, second));
}

test "zix webrtc sctp: heartbeat info, an opaque blob from a peer is echoed unchanged" {
    var request_buf: [32]u8 = undefined;
    const request = try writeInfo(&request_buf, "peer chose this");

    try std.testing.expectEqualStrings("peer chose this", try readInfo(request));

    var ack_buf: [32]u8 = undefined;
    const ack = try writeInfo(&ack_buf, try readInfo(request));

    try std.testing.expectEqualSlices(u8, request, ack);
}

test "zix webrtc sctp: heartbeat info, a blob that is not a probe decodes to nothing" {
    var buf: [32]u8 = undefined;
    const value = try writeInfo(&buf, "not sixteen");

    try std.testing.expect(readProbe(value) == null);
}

test "zix webrtc sctp: heartbeat info, an empty blob is legal" {
    var buf: [8]u8 = undefined;
    const value = try writeInfo(&buf, &.{});

    try std.testing.expectEqual(@as(usize, 0), (try readInfo(value)).len);
    try std.testing.expect(readProbe(value) == null);
}

test "zix webrtc sctp: heartbeat info, a chunk value with no info parameter errors" {
    var buf: [8]u8 = undefined;
    const value = try parameter.write(&buf, .STATE_COOKIE, &.{});

    try std.testing.expectError(error.ZixWebrtc_SctpHeartbeat_MissingInfo, readInfo(value));
    try std.testing.expect(readProbe(value) == null);
}

test "zix webrtc sctp: heartbeat info, an empty chunk value errors" {
    try std.testing.expectError(error.ZixWebrtc_SctpHeartbeat_MissingInfo, readInfo(&.{}));
}

test "zix webrtc sctp: heartbeat info, a malformed parameter region errors" {
    const broken: [4]u8 = .{ 0x00, 0x01, 0x00, 0x40 };

    try std.testing.expectError(error.ZixWebrtc_SctpHeartbeat_Truncated, readInfo(&broken));
}

test "zix webrtc sctp: heartbeat info, a buffer too small errors" {
    var buf: [PROBE_VALUE_LEN - 1]u8 = undefined;

    try std.testing.expectError(error.ZixWebrtc_SctpHeartbeat_NoSpace, writeProbe(&buf, .{
        .nonce = 1,
        .sent_ms = 1,
    }));
}

