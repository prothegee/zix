//! ZIX Webrtc sctp reconfig
//!
//! ### file: src/zix/udp/webrtc/sctp/reconfig.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! SCTP stream reconfiguration, the RE-CONFIG chunk (RFC 6525).
//!
//! ### note:
//!
//! - The chunk carries one or two of the request parameters, and the answer to any of them is a
//!   Re-configuration Response naming the same request sequence number. Requests and responses
//!   are matched by that number, never by order of arrival.
//! - The request sequence number starts at the sender's initial TSN and counts up by one per
//!   request. It is a separate counter from the TSN itself and never restarts.
//! - An outgoing reset request also carries the sender's last assigned TSN. The receiver holds
//!   the reset until it has taken everything up to that TSN, or the reset would drop data that
//!   was still in flight.
//! - A request with no stream numbers means every stream. That is a whole-association reset and
//!   is rarely what a data channel wants, so `streamCount` of zero is worth checking for.
//! - Both peers must have listed RE-CONFIG in SUPPORTED-EXTENSIONS during the handshake. The
//!   check belongs to the association, which is what saw both INITs.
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
        error.ZixWebrtc_SctpParameter_BadLength => Error.ZixWebrtc_SctpReconfig_BadLength,
        error.ZixWebrtc_SctpParameter_NoSpace => Error.ZixWebrtc_SctpReconfig_NoSpace,
        error.ZixWebrtc_SctpParameter_Truncated => Error.ZixWebrtc_SctpReconfig_Truncated,
    };
}

/// Pack a stream number list.
fn writeStreams(out: []u8, streams: []const u16) void {
    for (streams, 0..) |identifier, index| {
        std.mem.writeInt(u16, out[index * STREAM_LEN ..][0..2], identifier, .big);
    }
}

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// A parameter length below the parameter header size.
    ZixWebrtc_SctpReconfig_BadLength,
    /// The output buffer is too small.
    ZixWebrtc_SctpReconfig_NoSpace,
    /// Fewer bytes than the parameter needs, or a list ending mid-entry.
    ZixWebrtc_SctpReconfig_Truncated,
};

/// Request sequence, response sequence, last assigned TSN.
pub const OUTGOING_FIXED_LEN: usize = 12;

/// Request sequence only.
pub const INCOMING_FIXED_LEN: usize = 4;

/// Response sequence and result.
pub const RESPONSE_FIXED_LEN: usize = 8;

/// The response with both optional TSN fields present.
pub const RESPONSE_WITH_TSN_LEN: usize = RESPONSE_FIXED_LEN + 8;

/// Request sequence, stream count, reserved.
pub const ADD_STREAMS_LEN: usize = 8;

/// One stream number in a request list.
pub const STREAM_LEN: usize = 2;

/// How many stream numbers one request can name here. A data channel closes one stream pair at a
/// time, so the ceiling only exists to keep the list on the stack.
pub const MAX_STREAMS: usize = 32;

/// A request to reset this sender's own outgoing streams (RFC 6525 4.1).
pub const OutgoingReset = @import("reconfig/OutgoingReset.zig");

/// A request that the peer reset ITS outgoing streams (RFC 6525 4.2).
pub const IncomingReset = @import("reconfig/IncomingReset.zig");

/// The answer to any request (RFC 6525 4.4).
pub const Response = @import("reconfig/Response.zig");

/// A request to widen the association (RFC 6525 4.5, 4.6).
pub const AddStreams = @import("reconfig/AddStreams.zig");

/// The three numbers an outgoing reset request carries, without its stream list.
pub const OutgoingFields = @import("reconfig/OutgoingFields.zig");

/// What the peer made of a request (RFC 6525 4.4 Table 3).
pub const Result = @import("reconfig/result.zig").Result;

/// Read an Outgoing SSN Reset Request parameter value.
///
/// Param:
/// value - []const u8 (parameter value, so everything after the 4-byte parameter header)
///
/// Return:
/// - OutgoingReset borrowing `value`
/// - Error.ZixWebrtc_SctpReconfig_Truncated if the value is short or ends mid-stream-number
pub fn readOutgoingReset(value: []const u8) Error!OutgoingReset {
    if (value.len < OUTGOING_FIXED_LEN) return Error.ZixWebrtc_SctpReconfig_Truncated;

    const streams = value[OUTGOING_FIXED_LEN..];

    if (streams.len % STREAM_LEN != 0) return Error.ZixWebrtc_SctpReconfig_Truncated;

    return .{
        .request_sequence = std.mem.readInt(u32, value[0..4], .big),
        .response_sequence = std.mem.readInt(u32, value[4..8], .big),
        .last_assigned_tsn = std.mem.readInt(u32, value[8..12], .big),
        .streams = streams,
    };
}

/// Read an Incoming SSN Reset Request parameter value.
///
/// Param:
/// value - []const u8 (parameter value)
///
/// Return:
/// - IncomingReset borrowing `value`
/// - Error.ZixWebrtc_SctpReconfig_Truncated if the value is short or ends mid-stream-number
pub fn readIncomingReset(value: []const u8) Error!IncomingReset {
    if (value.len < INCOMING_FIXED_LEN) return Error.ZixWebrtc_SctpReconfig_Truncated;

    const streams = value[INCOMING_FIXED_LEN..];

    if (streams.len % STREAM_LEN != 0) return Error.ZixWebrtc_SctpReconfig_Truncated;

    return .{
        .request_sequence = std.mem.readInt(u32, value[0..4], .big),
        .streams = streams,
    };
}

/// Read a Re-configuration Response parameter value.
///
/// Param:
/// value - []const u8 (parameter value)
///
/// Return:
/// - Response
/// - Error.ZixWebrtc_SctpReconfig_Truncated if the value is shorter than the two required fields
pub fn readResponse(value: []const u8) Error!Response {
    if (value.len < RESPONSE_FIXED_LEN) return Error.ZixWebrtc_SctpReconfig_Truncated;

    var response: Response = .{
        .response_sequence = std.mem.readInt(u32, value[0..4], .big),
        .result = @fromBackingInt(@intCast(std.mem.readInt(u32, value[4..8], .big))),
    };

    // RFC 6525 4.4: either both TSN fields are there or neither is.
    if (value.len >= RESPONSE_WITH_TSN_LEN) {
        response.sender_next_tsn = std.mem.readInt(u32, value[8..12], .big);
        response.receiver_next_tsn = std.mem.readInt(u32, value[12..16], .big);
    }

    return response;
}

/// Read an Add Outgoing or Add Incoming Streams parameter value.
///
/// Param:
/// value - []const u8 (parameter value)
///
/// Return:
/// - AddStreams
/// - Error.ZixWebrtc_SctpReconfig_Truncated if the value is short
pub fn readAddStreams(value: []const u8) Error!AddStreams {
    if (value.len < ADD_STREAMS_LEN) return Error.ZixWebrtc_SctpReconfig_Truncated;

    return .{
        .request_sequence = std.mem.readInt(u32, value[0..4], .big),
        .count = std.mem.readInt(u16, value[4..6], .big),
    };
}

/// Write an Outgoing SSN Reset Request as a whole parameter.
///
/// Param:
/// out - []u8 (buffer to write into, from its start)
/// fields - OutgoingFields
/// streams - []const u16 (streams to reset, empty for all of them)
///
/// Return:
/// - []const u8, the whole parameter including its header and padding
/// - Error.ZixWebrtc_SctpReconfig_NoSpace, Error.ZixWebrtc_SctpReconfig_BadLength
pub fn writeOutgoingReset(
    out: []u8,
    fields: OutgoingFields,
    streams: []const u16,
) Error![]const u8 {
    var body: [OUTGOING_FIXED_LEN + MAX_STREAMS * STREAM_LEN]u8 = undefined;

    if (streams.len > MAX_STREAMS) return Error.ZixWebrtc_SctpReconfig_NoSpace;

    std.mem.writeInt(u32, body[0..4], fields.request_sequence, .big);
    std.mem.writeInt(u32, body[4..8], fields.response_sequence, .big);
    std.mem.writeInt(u32, body[8..12], fields.last_assigned_tsn, .big);
    writeStreams(body[OUTGOING_FIXED_LEN..], streams);

    return parameter.write(
        out,
        .OUTGOING_SSN_RESET,
        body[0 .. OUTGOING_FIXED_LEN + streams.len * STREAM_LEN],
    ) catch |err| parameterError(err);
}

/// Write an Incoming SSN Reset Request as a whole parameter.
///
/// Param:
/// out - []u8
/// request_sequence - u32
/// streams - []const u16 (streams the peer should reset, empty for all of them)
///
/// Return:
/// - []const u8, the whole parameter
/// - Error.ZixWebrtc_SctpReconfig_NoSpace, Error.ZixWebrtc_SctpReconfig_BadLength
pub fn writeIncomingReset(
    out: []u8,
    request_sequence: u32,
    streams: []const u16,
) Error![]const u8 {
    var body: [INCOMING_FIXED_LEN + MAX_STREAMS * STREAM_LEN]u8 = undefined;

    if (streams.len > MAX_STREAMS) return Error.ZixWebrtc_SctpReconfig_NoSpace;

    std.mem.writeInt(u32, body[0..4], request_sequence, .big);
    writeStreams(body[INCOMING_FIXED_LEN..], streams);

    return parameter.write(
        out,
        .INCOMING_SSN_RESET,
        body[0 .. INCOMING_FIXED_LEN + streams.len * STREAM_LEN],
    ) catch |err| parameterError(err);
}

/// Write a Re-configuration Response as a whole parameter.
///
/// Param:
/// out - []u8
/// response - Response (both TSN fields go out together or not at all)
///
/// Return:
/// - []const u8, the whole parameter
/// - Error.ZixWebrtc_SctpReconfig_NoSpace
pub fn writeResponse(out: []u8, response: Response) Error![]const u8 {
    var body: [RESPONSE_WITH_TSN_LEN]u8 = undefined;

    std.mem.writeInt(u32, body[0..4], response.response_sequence, .big);
    std.mem.writeInt(u32, body[4..8], @backingInt(response.result), .big);

    const sender = response.sender_next_tsn orelse
        return (parameter.write(
            out,
            .RECONFIG_RESPONSE,
            body[0..RESPONSE_FIXED_LEN],
        ) catch |err| parameterError(err));
    const receiver = response.receiver_next_tsn orelse
        return (parameter.write(
            out,
            .RECONFIG_RESPONSE,
            body[0..RESPONSE_FIXED_LEN],
        ) catch |err| parameterError(err));

    std.mem.writeInt(u32, body[8..12], sender, .big);
    std.mem.writeInt(u32, body[12..16], receiver, .big);

    return parameter.write(out, .RECONFIG_RESPONSE, &body) catch |err| parameterError(err);
}

/// Write an Add Outgoing or Add Incoming Streams request as a whole parameter.
///
/// Param:
/// out - []u8
/// kind - parameter.Type (ADD_OUTGOING_STREAMS or ADD_INCOMING_STREAMS)
/// request - AddStreams
///
/// Return:
/// - []const u8, the whole parameter
/// - Error.ZixWebrtc_SctpReconfig_NoSpace
pub fn writeAddStreams(out: []u8, kind: parameter.Type, request: AddStreams) Error![]const u8 {
    var body: [ADD_STREAMS_LEN]u8 = undefined;

    std.mem.writeInt(u32, body[0..4], request.request_sequence, .big);
    std.mem.writeInt(u16, body[4..6], request.count, .big);
    std.mem.writeInt(u16, body[6..8], 0, .big);

    return parameter.write(out, kind, &body) catch |err| parameterError(err);
}

/// One stream number out of a packed list.
pub fn readStream(streams: []const u8, index: usize) ?u16 {
    if (index >= streams.len / STREAM_LEN) return null;

    return std.mem.readInt(u16, streams[index * STREAM_LEN ..][0..2], .big);
}

/// Whether a packed list covers a stream. An empty list covers every stream.
pub fn listCovers(streams: []const u8, stream_identifier: u16) bool {
    if (streams.len == 0) return true;

    var index: usize = 0;
    while (readStream(streams, index)) |identifier| : (index += 1) {
        if (identifier == stream_identifier) return true;
    }

    return false;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sctp: reconfig outgoing, a request naming one stream round trips" {
    var buf: [64]u8 = undefined;
    const written = try writeOutgoingReset(&buf, .{
        .request_sequence = 1000,
        .response_sequence = 999,
        .last_assigned_tsn = 5000,
    }, &.{7});

    try parameter.validate(written);
    const found = parameter.find(written, .OUTGOING_SSN_RESET).?;
    const request = try readOutgoingReset(found.value);

    try std.testing.expectEqual(@as(u32, 1000), request.request_sequence);
    try std.testing.expectEqual(@as(u32, 999), request.response_sequence);
    try std.testing.expectEqual(@as(u32, 5000), request.last_assigned_tsn);
    try std.testing.expectEqual(@as(usize, 1), request.streamCount());
    try std.testing.expectEqual(@as(u16, 7), request.stream(0).?);
}

test "zix webrtc sctp: reconfig outgoing, the parameter length follows the RFC formula" {
    var buf: [64]u8 = undefined;
    const written = try writeOutgoingReset(&buf, .{
        .request_sequence = 1,
        .response_sequence = 0,
        .last_assigned_tsn = 2,
    }, &.{ 1, 2 });

    // 16 + 2 * N with the 4-byte parameter header counted, so 16 + 4 = 20.
    try std.testing.expectEqual(@as(u16, 20), std.mem.readInt(u16, written[2..4], .big));
}

test "zix webrtc sctp: reconfig outgoing, an empty list means every stream" {
    var buf: [64]u8 = undefined;
    const written = try writeOutgoingReset(&buf, .{
        .request_sequence = 1,
        .response_sequence = 0,
        .last_assigned_tsn = 2,
    }, &.{});

    const request = try readOutgoingReset(parameter.find(written, .OUTGOING_SSN_RESET).?.value);

    try std.testing.expectEqual(@as(usize, 0), request.streamCount());
    try std.testing.expect(request.covers(0));
    try std.testing.expect(request.covers(65535));
}

test "zix webrtc sctp: reconfig outgoing, a named list covers only what it names" {
    var buf: [64]u8 = undefined;
    const written = try writeOutgoingReset(&buf, .{
        .request_sequence = 1,
        .response_sequence = 0,
        .last_assigned_tsn = 2,
    }, &.{ 4, 9 });

    const request = try readOutgoingReset(parameter.find(written, .OUTGOING_SSN_RESET).?.value);

    try std.testing.expect(request.covers(4));
    try std.testing.expect(request.covers(9));
    try std.testing.expect(!request.covers(5));
}

test "zix webrtc sctp: reconfig incoming, a request round trips" {
    var buf: [64]u8 = undefined;
    const written = try writeIncomingReset(&buf, 77, &.{ 2, 3, 4 });

    try parameter.validate(written);
    const request = try readIncomingReset(parameter.find(written, .INCOMING_SSN_RESET).?.value);

    try std.testing.expectEqual(@as(u32, 77), request.request_sequence);
    try std.testing.expectEqual(@as(usize, 3), request.streamCount());
    try std.testing.expectEqual(@as(u16, 3), request.stream(1).?);
    try std.testing.expect(request.stream(3) == null);
}

test "zix webrtc sctp: reconfig response, both TSN fields travel together" {
    var buf: [32]u8 = undefined;
    const written = try writeResponse(&buf, .{
        .response_sequence = 1000,
        .result = .SUCCESS_PERFORMED,
        .sender_next_tsn = 4000,
        .receiver_next_tsn = 9000,
    });

    try std.testing.expectEqual(@as(u16, 20), std.mem.readInt(u16, written[2..4], .big));

    const response = try readResponse(parameter.find(written, .RECONFIG_RESPONSE).?.value);

    try std.testing.expectEqual(@as(u32, 4000), response.sender_next_tsn.?);
    try std.testing.expectEqual(@as(u32, 9000), response.receiver_next_tsn.?);
}

test "zix webrtc sctp: reconfig response, one TSN field alone is written as neither" {
    var buf: [32]u8 = undefined;
    const written = try writeResponse(&buf, .{
        .response_sequence = 1,
        .result = .SUCCESS_PERFORMED,
        .sender_next_tsn = 4000,
    });

    // RFC 6525 4.4 allows both or neither, so a half-filled answer goes out as the short form.
    try std.testing.expectEqual(@as(u16, 12), std.mem.readInt(u16, written[2..4], .big));
}

test "zix webrtc sctp: reconfig response, nothing to do still counts as success" {
    var buf: [32]u8 = undefined;
    const written = try writeResponse(&buf, .{
        .response_sequence = 1,
        .result = .SUCCESS_NOTHING_TO_DO,
    });

    const response = try readResponse(parameter.find(written, .RECONFIG_RESPONSE).?.value);

    try std.testing.expect(response.isSuccess());
}

test "zix webrtc sctp: reconfig response, an unknown result comes back as a number" {
    var buf: [32]u8 = undefined;
    const written = try writeResponse(&buf, .{
        .response_sequence = 1,
        .result = @fromBackingInt(@intCast(99)),
    });
    const response = try readResponse(parameter.find(written, .RECONFIG_RESPONSE).?.value);

    try std.testing.expectEqual(@as(u32, 99), @backingInt(response.result));
    try std.testing.expect(!response.isSuccess());
}

test "zix webrtc sctp: reconfig add streams, both directions use the same layout" {
    var buf: [32]u8 = undefined;

    const outgoing = try writeAddStreams(&buf, .ADD_OUTGOING_STREAMS, .{
        .request_sequence = 5,
        .count = 16,
    });
    const request = try readAddStreams(parameter.find(outgoing, .ADD_OUTGOING_STREAMS).?.value);

    try std.testing.expectEqual(@as(u32, 5), request.request_sequence);
    try std.testing.expectEqual(@as(u16, 16), request.count);
    try std.testing.expectEqual(@as(u16, 12), std.mem.readInt(u16, outgoing[2..4], .big));

    var other: [32]u8 = undefined;
    const incoming = try writeAddStreams(&other, .ADD_INCOMING_STREAMS, .{
        .request_sequence = 6,
        .count = 8,
    });

    try std.testing.expectEqual(
        @as(u16, 8),
        (try readAddStreams(parameter.find(incoming, .ADD_INCOMING_STREAMS).?.value)).count,
    );
}

test "zix webrtc sctp: reconfig read, a value shorter than its fixed fields errors" {
    const short: [11]u8 = @splat(0);

    try std.testing.expectError(
        error.ZixWebrtc_SctpReconfig_Truncated,
        readOutgoingReset(&short),
    );
    try std.testing.expectError(
        error.ZixWebrtc_SctpReconfig_Truncated,
        readIncomingReset(short[0..3]),
    );
    try std.testing.expectError(
        error.ZixWebrtc_SctpReconfig_Truncated,
        readResponse(short[0..7]),
    );
    try std.testing.expectError(
        error.ZixWebrtc_SctpReconfig_Truncated,
        readAddStreams(short[0..7]),
    );
}

test "zix webrtc sctp: reconfig read, a stream list ending mid-number errors" {
    const ragged: [13]u8 = @splat(0);

    try std.testing.expectError(
        error.ZixWebrtc_SctpReconfig_Truncated,
        readOutgoingReset(&ragged),
    );
    try std.testing.expectError(
        error.ZixWebrtc_SctpReconfig_Truncated,
        readIncomingReset(ragged[0..5]),
    );
}

test "zix webrtc sctp: reconfig write, more streams than the ceiling errors" {
    var buf: [256]u8 = undefined;
    const many: [MAX_STREAMS + 1]u16 = @splat(1);

    try std.testing.expectError(
        error.ZixWebrtc_SctpReconfig_NoSpace,
        writeIncomingReset(&buf, 1, &many),
    );
}

test "zix webrtc sctp: reconfig write, a buffer too small errors" {
    var buf: [8]u8 = undefined;

    try std.testing.expectError(
        error.ZixWebrtc_SctpReconfig_NoSpace,
        writeIncomingReset(&buf, 1, &.{ 1, 2 }),
    );
}

