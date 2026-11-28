//! ZIX Http3 h3 ControlStream
//!
//! ### file: src/zix/udp/http3/h3/ControlStream.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The control stream rules (RFC 9114 6.2.1): exactly one control stream, SETTINGS
//! first.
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
const FrameType = @import("frame_type.zig").FrameType;

// --------------------------------------------------------- //
// Fields:

/// True once the control stream is open.
open: bool = false,
/// True once SETTINGS arrived.
settings_seen: bool = false,

const Self = @This();

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The first control frame was not SETTINGS: H3_MISSING_SETTINGS
    ZixHttp3_ControlStream_MissingSettings,
    /// A second control stream: H3_STREAM_CREATION_ERROR
    ZixHttp3_ControlStream_StreamCreationError,
};

/// Open the single control stream.
///
/// Return:
/// - void
/// - Error.ZixHttp3_ControlStream_StreamCreationError on a second one
pub fn openStream(self: *Self) Error!void {
    if (self.open) return Error.ZixHttp3_ControlStream_StreamCreationError;

    self.open = true;
}

/// Process a control stream frame. The first one MUST be SETTINGS.
///
/// Param:
/// frame - FrameType (the received frame)
///
/// Return:
/// - void
/// - Error.ZixHttp3_ControlStream_MissingSettings when SETTINGS is not first
pub fn onFrame(self: *Self, frame: FrameType) Error!void {
    if (!self.settings_seen and frame != .settings) {
        return Error.ZixHttp3_ControlStream_MissingSettings;
    }

    self.settings_seen = true;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 h3: ControlStream, SETTINGS first then any frame" {
    var control: Self = .{};
    try control.openStream();
    try control.onFrame(.settings);
    try control.onFrame(.goaway);

    try std.testing.expect(control.settings_seen);
}

test "zix http3 h3: ControlStream, a second stream is StreamCreationError" {
    var control: Self = .{};
    try control.openStream();

    try std.testing.expectError(
        Error.ZixHttp3_ControlStream_StreamCreationError,
        control.openStream(),
    );
}

test "zix http3 h3: ControlStream, another first frame is MissingSettings" {
    var control: Self = .{};
    try control.openStream();

    try std.testing.expectError(
        Error.ZixHttp3_ControlStream_MissingSettings,
        control.onFrame(.goaway),
    );
}

