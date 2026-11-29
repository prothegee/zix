//! ZIX Http3 h3 qpack StreamRegistry
//!
//! ### file: src/zix/udp/http3/h3/qpack/StreamRegistry.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The at most one rule for the QPACK encoder and decoder streams (RFC 9204 4.2).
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
const qpack = @import("qpack.zig");

// --------------------------------------------------------- //
// Fields:

/// True once the encoder stream is open.
encoder_open: bool = false,
/// True once the decoder stream is open.
decoder_open: bool = false,

const Self = @This();

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// A second encoder or decoder stream: H3_STREAM_CREATION_ERROR
    ZixHttp3_StreamRegistry_StreamCreationError,
};

/// Register a unidirectional stream type. Other types are ignored.
///
/// Param:
/// stream_type - u64 (the stream type)
///
/// Return:
/// - void
/// - Error.ZixHttp3_StreamRegistry_StreamCreationError on a second QPACK stream
pub fn register(self: *Self, stream_type: u64) Error!void {
    switch (stream_type) {
        qpack.ENCODER_STREAM_TYPE => {
            if (self.encoder_open) return Error.ZixHttp3_StreamRegistry_StreamCreationError;

            self.encoder_open = true;
        },
        qpack.DECODER_STREAM_TYPE => {
            if (self.decoder_open) return Error.ZixHttp3_StreamRegistry_StreamCreationError;

            self.decoder_open = true;
        },
        else => {},
    }
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 h3 qpack: StreamRegistry, opens one stream of each type" {
    var registry: Self = .{};
    try registry.register(qpack.ENCODER_STREAM_TYPE);
    try registry.register(qpack.DECODER_STREAM_TYPE);

    try std.testing.expect(registry.encoder_open);
    try std.testing.expect(registry.decoder_open);
}

test "zix http3 h3 qpack: StreamRegistry, a second encoder stream is StreamCreationError" {
    var registry: Self = .{};
    try registry.register(qpack.ENCODER_STREAM_TYPE);

    try std.testing.expectError(
        Error.ZixHttp3_StreamRegistry_StreamCreationError,
        registry.register(qpack.ENCODER_STREAM_TYPE),
    );
}

test "zix http3 h3 qpack: StreamRegistry, a second decoder stream is StreamCreationError" {
    var registry: Self = .{};
    try registry.register(qpack.DECODER_STREAM_TYPE);

    try std.testing.expectError(
        Error.ZixHttp3_StreamRegistry_StreamCreationError,
        registry.register(qpack.DECODER_STREAM_TYPE),
    );
}

test "zix http3 h3 qpack: StreamRegistry, other stream types are ignored" {
    var registry: Self = .{};
    try registry.register(0x00);
    try registry.register(0x00);

    try std.testing.expect(!registry.encoder_open);
}

