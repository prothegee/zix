//! ZIX Http3 quic close
//!
//! ### file: src/zix/udp/http3/quic/close.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! QUIC connection close, stateless reset, and anti-amplification (RFC 9000 19.19,
//! 10.2, 10.3, 8.1).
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
const varint = @import("varint.zig");

// --------------------------------------------------------- //
// Private:

/// Read one variable-length field and advance the cursor.
fn readField(data: []const u8, pos: *usize) Error!u64 {
    const value = varint.read(data[pos.*..]) catch |err| switch (err) {
        error.ZixHttp3_Varint_Truncated => return Error.ZixHttp3_Close_Truncated,
    };
    pos.* += value.len;

    return value.value;
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The payload ends inside the frame
    ZixHttp3_Close_Truncated,
    /// Not a CONNECTION_CLOSE frame type
    ZixHttp3_Close_ProtocolViolation,
};

/// A parsed CONNECTION_CLOSE frame.
pub const ConnClose = @import("ConnClose.zig");

/// The termination states.
pub const CloseState = @import("close_state.zig").CloseState;

/// The termination events.
pub const CloseEvent = @import("close_event.zig").CloseEvent;

/// The anti-amplification budget.
pub const AntiAmplification = @import("AntiAmplification.zig");

/// Parse a CONNECTION_CLOSE frame from its type byte (RFC 9000 19.19).
///
/// Param:
/// data - []const u8 (the payload, from the type byte)
///
/// Return:
/// - ConnClose (the reason is a view into `data`)
/// - Error.ZixHttp3_Close_Truncated when the payload ends inside the frame
/// - Error.ZixHttp3_Close_ProtocolViolation when the type is not 0x1c or 0x1d
pub fn parseConnectionClose(data: []const u8) Error!ConnClose {
    var pos: usize = 0;

    const frame_kind = try readField(data, &pos);
    if (frame_kind != 0x1c and frame_kind != 0x1d) return Error.ZixHttp3_Close_ProtocolViolation;

    const is_application = frame_kind == 0x1d;
    const error_code = try readField(data, &pos);
    const frame_type = if (is_application) 0 else try readField(data, &pos);

    const reason_len = try readField(data, &pos);
    if (reason_len > data.len - pos) return Error.ZixHttp3_Close_Truncated;

    return .{
        .is_application = is_application,
        .error_code = error_code,
        .frame_type = frame_type,
        .reason = data[pos .. pos + @as(usize, @intCast(reason_len))],
    };
}

/// Apply a termination event (RFC 9000 10.2.1, 10.2.2).
///
/// Param:
/// state - CloseState (the current state)
/// event - CloseEvent (the event)
///
/// Return:
/// - ?CloseState (the next state, null when the event is not legal there)
pub fn closeTransition(state: CloseState, event: CloseEvent) ?CloseState {
    return switch (state) {
        .open => switch (event) {
            .send_close => .closing,
            .recv_close => .draining,
            .timeout => null,
        },
        .closing => switch (event) {
            .recv_close => .draining,
            .timeout => .closed,
            .send_close => null,
        },
        .draining => switch (event) {
            .timeout => .closed,
            .send_close, .recv_close => null,
        },
        .closed => null,
    };
}

/// Whether an endpoint may still send in a termination state (RFC 9000 10.2.2):
/// draining sends nothing.
///
/// Param:
/// state - CloseState (the current state)
///
/// Return:
/// - bool (true for open and closing)
pub fn maySendInState(state: CloseState) bool {
    return state == .open or state == .closing;
}

/// Detect a Stateless Reset by the trailing 16 bytes (RFC 9000 10.3.1). A datagram
/// below 21 bytes is never a valid packet, so it is never a reset.
///
/// Param:
/// datagram - []const u8 (the received datagram)
/// token - [16]u8 (the stateless reset token of the connection)
///
/// Return:
/// - bool (true when the tail matches the token)
pub fn isStatelessReset(datagram: []const u8, token: [16]u8) bool {
    if (datagram.len < 21) return false;

    return std.crypto.timing_safe.eql([16]u8, datagram[datagram.len - 16 ..][0..16].*, token);
}

/// Whether a Stateless Reset of `reset_len` bytes may answer a `received_len` byte
/// packet (RFC 9000 10.3): it MUST be less than three times larger.
///
/// Param:
/// received_len - usize (the triggering packet size)
/// reset_len - usize (the reset size)
///
/// Return:
/// - bool (true when allowed)
pub fn resetSizeAllowed(received_len: usize, reset_len: usize) bool {
    return reset_len < 3 * received_len;
}

/// Whether a datagram carrying a client Initial meets the 1200-byte floor
/// (RFC 9000 8.1, 14.1).
///
/// Param:
/// size - usize (the datagram size)
///
/// Return:
/// - bool (true at 1200 bytes or more)
pub fn initialDatagramValid(size: usize) bool {
    return size >= 1200;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testHex(comptime text: []const u8) [text.len / 2]u8 {
    const bytes = comptime blk: {
        var buf: [text.len / 2]u8 = undefined;
        _ = std.fmt.hexToBytes(&buf, text) catch |err| switch (err) {
            error.InvalidCharacter,
            error.InvalidLength,
            error.NoSpaceLeft,
            => @compileError("malformed test hex"),
        };

        break :blk buf;
    };

    return bytes;
}

const TEST_TOKEN = testHex("a0a1a2a3a4a5a6a7a8a9aaabacadaeaf");

test "zix http3 quic: close, parses the QUIC variant" {
    const close = try parseConnectionClose(&testHex("1c070002" ++ "6f6b"));

    try std.testing.expect(!close.is_application);
    try std.testing.expectEqual(@as(u64, 7), close.error_code);
    try std.testing.expectEqual(@as(u64, 0), close.frame_type);
    try std.testing.expectEqualStrings("ok", close.reason);
}

test "zix http3 quic: close, the application variant has no frame type" {
    const close = try parseConnectionClose(&testHex("1d0100"));

    try std.testing.expect(close.is_application);
    try std.testing.expectEqual(@as(u64, 1), close.error_code);
    try std.testing.expectEqual(@as(usize, 0), close.reason.len);
}

test "zix http3 quic: close, another frame type is ProtocolViolation" {
    try std.testing.expectError(
        Error.ZixHttp3_Close_ProtocolViolation,
        parseConnectionClose(&testHex("1e0100")),
    );
}

test "zix http3 quic: close, a reason past the payload is Truncated" {
    try std.testing.expectError(
        Error.ZixHttp3_Close_Truncated,
        parseConnectionClose(&testHex("1d01056f6b")),
    );
}

test "zix http3 quic: close, closeTransition follows RFC 9000 10.2" {
    try std.testing.expectEqual(CloseState.closing, closeTransition(.open, .send_close).?);
    try std.testing.expectEqual(CloseState.draining, closeTransition(.open, .recv_close).?);
    try std.testing.expectEqual(CloseState.draining, closeTransition(.closing, .recv_close).?);
    try std.testing.expectEqual(CloseState.closed, closeTransition(.closing, .timeout).?);
    try std.testing.expectEqual(CloseState.closed, closeTransition(.draining, .timeout).?);
}

test "zix http3 quic: close, closeTransition rejects an illegal event" {
    try std.testing.expect(closeTransition(.open, .timeout) == null);
    try std.testing.expect(closeTransition(.draining, .send_close) == null);
    try std.testing.expect(closeTransition(.closed, .recv_close) == null);
}

test "zix http3 quic: close, draining sends nothing" {
    try std.testing.expect(!maySendInState(.draining));
    try std.testing.expect(!maySendInState(.closed));
    try std.testing.expect(maySendInState(.closing));
}

test "zix http3 quic: close, isStatelessReset matches the trailing token" {
    const datagram = testHex("411122334455667788" ++ "a0a1a2a3a4a5a6a7a8a9aaabacadaeaf");

    try std.testing.expect(isStatelessReset(&datagram, TEST_TOKEN));
}

test "zix http3 quic: close, isStatelessReset rejects another tail" {
    const datagram = testHex("411122334455667788" ++ "ffffffffffffffffffffffffffffffff");

    try std.testing.expect(!isStatelessReset(&datagram, TEST_TOKEN));
}

test "zix http3 quic: close, isStatelessReset below 21 bytes is false" {
    const datagram = testHex("a0a1a2a3a4a5a6a7a8a9aaabacadaeaf11223344");

    try std.testing.expect(!isStatelessReset(&datagram, TEST_TOKEN));
}

test "zix http3 quic: close, resetSizeAllowed stays below three times" {
    try std.testing.expect(!resetSizeAllowed(20, 60));
    try std.testing.expect(resetSizeAllowed(20, 59));
}

test "zix http3 quic: close, initialDatagramValid holds the 1200-byte floor" {
    try std.testing.expect(initialDatagramValid(1200));
    try std.testing.expect(!initialDatagramValid(1199));
}

