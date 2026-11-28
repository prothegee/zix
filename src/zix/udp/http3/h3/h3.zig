//! ZIX Http3 h3
//!
//! ### file: src/zix/udp/http3/h3/h3.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! HTTP/3 framing and message rules (RFC 9114): stream and frame types, the frame
//! per stream matrix, the request frame sequence, message validation, and the error
//! codes.
//!
//! ### note:
//!
//! Tested but not wired into the serve path, as in the old tree. The serve path
//! parses the minimal HTTP/3 framing inline.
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

pub const Error = error {
    /// A malformed message: H3_MESSAGE_ERROR (RFC 9114 4.1.2)
    ZixHttp3_H3_MessageError,
};

/// The HTTP/3 frame types.
pub const FrameType = @import("frame_type.zig").FrameType;

/// The control stream rules.
pub const ControlStream = @import("ControlStream.zig");

/// The request frame sequence positions.
pub const RequestState = @import("request_state.zig").RequestState;

/// One decompressed field line.
pub const Field = @import("Field.zig");

/// Request or response.
pub const MessageKind = @import("message_kind.zig").MessageKind;

/// The connection side.
pub const Role = @import("role.zig").Role;

/// The GOAWAY identifier tracker.
pub const GoawayTracker = @import("GoawayTracker.zig");

/// The MAX_PUSH_ID tracker.
pub const MaxPushIdTracker = @import("MaxPushIdTracker.zig");

/// The HTTP/3 error codes.
pub const Http3Error = @import("http3_error.zig").Http3Error;

/// The control stream type (RFC 9114 6.2.1).
pub const CONTROL_STREAM: u64 = 0x00;

/// The push stream type (RFC 9114 6.2.2).
pub const PUSH_STREAM: u64 = 0x01;

/// The QPACK encoder stream type (RFC 9204 4.2).
pub const QPACK_ENCODER_STREAM: u64 = 0x02;

/// The QPACK decoder stream type (RFC 9204 4.2).
pub const QPACK_DECODER_STREAM: u64 = 0x03;

/// Whether a frame may appear on the control stream (RFC 9114 7.2). DATA, HEADERS,
/// and PUSH_PROMISE there are H3_FRAME_UNEXPECTED.
///
/// Param:
/// frame - FrameType (the frame)
///
/// Return:
/// - bool (true when allowed)
pub fn frameAllowedOnControl(frame: FrameType) bool {
    return switch (frame) {
        .settings, .goaway, .max_push_id, .cancel_push => true,
        .data, .headers, .push_promise => false,
    };
}

/// Whether a frame may appear on a request stream (RFC 9114 7.2). SETTINGS, GOAWAY,
/// MAX_PUSH_ID, and CANCEL_PUSH there are H3_FRAME_UNEXPECTED.
///
/// Param:
/// frame - FrameType (the frame)
///
/// Return:
/// - bool (true when allowed)
pub fn frameAllowedOnRequest(frame: FrameType) bool {
    return switch (frame) {
        .headers, .data, .push_promise => true,
        .settings, .goaway, .max_push_id, .cancel_push => false,
    };
}

/// Advance the request frame sequence (RFC 9114 4.1).
///
/// Param:
/// state - RequestState (the current position)
/// frame - FrameType (the received frame)
///
/// Return:
/// - ?RequestState (the next position, null on H3_FRAME_UNEXPECTED)
pub fn requestFrameTransition(state: RequestState, frame: FrameType) ?RequestState {
    return switch (state) {
        .initial => if (frame == .headers) .header_seen else null,
        .header_seen => switch (frame) {
            .data => .header_seen,
            .headers => .trailer_seen,
            .cancel_push, .settings, .push_promise, .goaway, .max_push_id => null,
        },
        .trailer_seen => null,
    };
}

/// Whether a field name is connection specific, prohibited in HTTP/3 (RFC 9114 4.2).
///
/// Param:
/// name - []const u8 (the field name)
///
/// Return:
/// - bool (true when prohibited)
pub fn connectionSpecific(name: []const u8) bool {
    const prohibited = [_][]const u8{
        "connection",
        "keep-alive",
        "proxy-connection",
        "transfer-encoding",
        "upgrade",
    };
    for (prohibited) |bad| {
        if (std.mem.eql(u8, name, bad)) return true;
    }

    return false;
}

/// Validate a decompressed message (RFC 9114 4.1.2, 4.2, 4.3): lowercase names,
/// pseudo fields first, the mandatory and prohibited pseudo fields, no connection
/// specific field, and Content-Length equal to the DATA sum.
///
/// Param:
/// kind - MessageKind (request or response)
/// fields - []const Field (the field list, in order)
/// content_length - ?u64 (the declared Content-Length)
/// data_total - u64 (the summed DATA length)
///
/// Return:
/// - void
/// - Error.ZixHttp3_H3_MessageError on any malformed condition
pub fn validateMessage(
    kind: MessageKind,
    fields: []const Field,
    content_length: ?u64,
    data_total: u64,
) Error!void {
    var seen_regular = false;
    var method: ?[]const u8 = null;
    var has_scheme = false;
    var has_path = false;
    var has_authority = false;
    var has_status = false;

    for (fields) |entry| {
        for (entry.name) |c| {
            if (c >= 'A' and c <= 'Z') return Error.ZixHttp3_H3_MessageError;
        }

        if (entry.name.len == 0 or entry.name[0] != ':') {
            seen_regular = true;
            if (connectionSpecific(entry.name)) return Error.ZixHttp3_H3_MessageError;

            continue;
        }

        if (seen_regular) return Error.ZixHttp3_H3_MessageError;

        if (std.mem.eql(u8, entry.name, ":method")) {
            method = entry.value;
        } else if (std.mem.eql(u8, entry.name, ":scheme")) {
            has_scheme = true;
        } else if (std.mem.eql(u8, entry.name, ":path")) {
            has_path = true;
        } else if (std.mem.eql(u8, entry.name, ":authority")) {
            has_authority = true;
        } else if (std.mem.eql(u8, entry.name, ":status")) {
            has_status = true;
        } else {
            return Error.ZixHttp3_H3_MessageError;
        }
    }

    switch (kind) {
        .request => {
            if (has_status) return Error.ZixHttp3_H3_MessageError;

            const verb = method orelse return Error.ZixHttp3_H3_MessageError;
            if (std.mem.eql(u8, verb, "CONNECT")) {
                const bad_connect = !has_authority or has_scheme or has_path;
                if (bad_connect) return Error.ZixHttp3_H3_MessageError;
            } else if (!has_scheme or !has_path) {
                return Error.ZixHttp3_H3_MessageError;
            }
        },
        .response => {
            if (!has_status) return Error.ZixHttp3_H3_MessageError;

            const request_field = method != null or has_scheme or has_path or has_authority;
            if (request_field) return Error.ZixHttp3_H3_MessageError;
        },
    }

    if (content_length) |declared| {
        if (declared != data_total) return Error.ZixHttp3_H3_MessageError;
    }
}

/// Whether `validateMessage` reports H3_MESSAGE_ERROR.
///
/// Param:
/// kind - MessageKind (request or response)
/// fields - []const Field (the field list, in order)
/// content_length - ?u64 (the declared Content-Length)
/// data_total - u64 (the summed DATA length)
///
/// Return:
/// - bool (true when malformed)
pub fn isMalformed(
    kind: MessageKind,
    fields: []const Field,
    content_length: ?u64,
    data_total: u64,
) bool {
    validateMessage(kind, fields, content_length, data_total) catch |err| switch (err) {
        error.ZixHttp3_H3_MessageError => return true,
    };

    return false;
}

/// Whether a role may send a frame (RFC 9114 7.2.5, 7.2.7): MAX_PUSH_ID is client
/// only, PUSH_PROMISE server only.
///
/// Param:
/// frame - FrameType (the frame)
/// sender - Role (the sending side)
///
/// Return:
/// - bool (true when allowed)
pub fn frameSendableBy(frame: FrameType, sender: Role) bool {
    return switch (frame) {
        .max_push_id => sender == .client,
        .push_promise => sender == .server,
        .data, .headers, .cancel_push, .settings, .goaway => true,
    };
}

/// Whether an error code is in the reserved grease range 0x1f * N + 0x21
/// (RFC 9114 8.1), equivalent to H3_NO_ERROR.
///
/// Param:
/// code - u64 (the error code)
///
/// Return:
/// - bool (true when reserved)
pub fn isReservedErrorCode(code: u64) bool {
    if (code < 0x21) return false;

    return (code - 0x21) % 0x1f == 0;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const TEST_REQUEST = [_]Field{
    .{
        .name = ":method",
        .value = "GET",
    },
    .{
        .name = ":scheme",
        .value = "https",
    },
    .{
        .name = ":path",
        .value = "/",
    },
    .{
        .name = "user-agent",
        .value = "zix",
    },
};

const TEST_RESPONSE = [_]Field{
    .{
        .name = ":status",
        .value = "200",
    },
    .{
        .name = "content-type",
        .value = "text/plain",
    },
};

fn testField(name: []const u8, value: []const u8) Field {
    return .{
        .name = name,
        .value = value,
    };
}

test "zix http3 h3: h3, the stream type values follow RFC 9114 6.2" {
    try std.testing.expectEqual(@as(u64, 0x00), CONTROL_STREAM);
    try std.testing.expectEqual(@as(u64, 0x01), PUSH_STREAM);
    try std.testing.expectEqual(@as(u64, 0x02), QPACK_ENCODER_STREAM);
    try std.testing.expectEqual(@as(u64, 0x03), QPACK_DECODER_STREAM);
}

test "zix http3 h3: h3, the frame per stream matrix follows RFC 9114 7.2" {
    try std.testing.expect(frameAllowedOnControl(.settings));
    try std.testing.expect(!frameAllowedOnRequest(.settings));
    try std.testing.expect(frameAllowedOnRequest(.headers));
    try std.testing.expect(!frameAllowedOnControl(.headers));
    try std.testing.expect(!frameAllowedOnRequest(.goaway));
}

test "zix http3 h3: h3, requestFrameTransition follows RFC 9114 4.1" {
    const first = requestFrameTransition(.initial, .headers).?;
    const body = requestFrameTransition(.header_seen, .data).?;

    try std.testing.expectEqual(RequestState.header_seen, first);
    try std.testing.expectEqual(RequestState.header_seen, body);
    try std.testing.expectEqual(
        RequestState.trailer_seen,
        requestFrameTransition(.header_seen, .headers).?,
    );
}

test "zix http3 h3: h3, DATA before HEADERS is unexpected" {
    try std.testing.expect(requestFrameTransition(.initial, .data) == null);
    try std.testing.expect(requestFrameTransition(.trailer_seen, .data) == null);
    try std.testing.expect(requestFrameTransition(.header_seen, .settings) == null);
}

test "zix http3 h3: h3, a well formed request passes" {
    try std.testing.expect(!isMalformed(.request, &TEST_REQUEST, null, 0));
}

test "zix http3 h3: h3, CONNECT needs only the authority" {
    const connect = [_]Field{
        testField(":method", "CONNECT"),
        testField(":authority", "example.com:443"),
    };

    try std.testing.expect(!isMalformed(.request, &connect, null, 0));
}

test "zix http3 h3: h3, a well formed response passes" {
    try std.testing.expect(!isMalformed(.response, &TEST_RESPONSE, null, 0));
}

test "zix http3 h3: h3, a request without method is malformed" {
    const no_method = [_]Field{
        testField(":scheme", "https"),
        testField(":path", "/"),
    };

    try std.testing.expectError(
        Error.ZixHttp3_H3_MessageError,
        validateMessage(.request, &no_method, null, 0),
    );
}

test "zix http3 h3: h3, an uppercase name is malformed" {
    const uppercase = [_]Field{
        testField(":method", "GET"),
        testField(":scheme", "https"),
        testField(":path", "/"),
        testField("User-Agent", "zix"),
    };

    try std.testing.expect(isMalformed(.request, &uppercase, null, 0));
}

test "zix http3 h3: h3, a pseudo field after a regular one is malformed" {
    const pseudo_after = [_]Field{
        testField(":method", "GET"),
        testField("user-agent", "zix"),
        testField(":scheme", "https"),
        testField(":path", "/"),
    };

    try std.testing.expect(isMalformed(.request, &pseudo_after, null, 0));
}

test "zix http3 h3: h3, a connection specific field is malformed" {
    const conn_specific = [_]Field{
        testField(":status", "200"),
        testField("connection", "keep-alive"),
    };

    try std.testing.expect(isMalformed(.response, &conn_specific, null, 0));
}

test "zix http3 h3: h3, an unknown pseudo field is malformed" {
    const unknown = [_]Field{
        testField(":method", "GET"),
        testField(":scheme", "https"),
        testField(":path", "/"),
        testField(":protocol", "x"),
    };

    try std.testing.expect(isMalformed(.request, &unknown, null, 0));
}

test "zix http3 h3: h3, a response with a request field is malformed" {
    const mixed = [_]Field{
        testField(":status", "200"),
        testField(":path", "/"),
    };

    try std.testing.expect(isMalformed(.response, &mixed, null, 0));
}

test "zix http3 h3: h3, Content-Length must equal the DATA sum" {
    try std.testing.expect(!isMalformed(.response, &TEST_RESPONSE, 5, 5));
    try std.testing.expect(isMalformed(.response, &TEST_RESPONSE, 5, 3));
}

test "zix http3 h3: h3, frameSendableBy follows the push direction" {
    try std.testing.expect(frameSendableBy(.max_push_id, .client));
    try std.testing.expect(!frameSendableBy(.max_push_id, .server));
    try std.testing.expect(frameSendableBy(.push_promise, .server));
    try std.testing.expect(!frameSendableBy(.push_promise, .client));
    try std.testing.expect(frameSendableBy(.data, .client));
}

test "zix http3 h3: h3, isReservedErrorCode matches the grease range" {
    try std.testing.expect(isReservedErrorCode(0x21));
    try std.testing.expect(isReservedErrorCode(0x40));
    try std.testing.expect(!isReservedErrorCode(0x20));
    try std.testing.expect(!isReservedErrorCode(0x0105));
}

