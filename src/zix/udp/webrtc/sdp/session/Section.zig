//! ZIX Webrtc sdp session Section
//!
//! ### file: src/zix/udp/webrtc/sdp/session/Section.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One media section, borrowed from the description it came from.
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
const media = @import("../media.zig");

// --------------------------------------------------------- //
// Fields:

/// The `m=` line value, everything after `m=`.
media_value: []const u8,
/// The whole section, its `m=` line included, so an attribute search covers it.
text: []const u8,

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// Map a media error onto the same condition of this module.
fn mediaError(err: media.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_SdpMedia_BadPort => Error.ZixWebrtc_SdpSessionSection_BadPort,
        error.ZixWebrtc_SdpMedia_Malformed => Error.ZixWebrtc_SdpSessionSection_Malformed,
    };
}

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// A port outside what the field holds.
    ZixWebrtc_SdpSessionSection_BadPort,
    /// A line without a type character followed by an equals sign.
    ZixWebrtc_SdpSessionSection_Malformed,
};

/// Read the `m=` line.
///
/// Return:
/// - media.Media borrowing this section
/// - Error.ZixWebrtc_SdpSessionSection_Malformed, Error.ZixWebrtc_SdpSessionSection_BadPort
pub fn mediaLine(self: Self) Error!media.Media {
    return media.read(self.media_value) catch |err| mediaError(err);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix webrtc sdp: session Section, mediaLine reads the line" {
    const section: Self = .{
        .media_value = "audio 9 UDP/TLS/RTP/SAVPF 111",
        .text = "",
    };

    try std.testing.expectEqualStrings("audio", (try section.mediaLine()).media);
}

test "zix webrtc sdp: session Section, a malformed line is refused" {
    const section: Self = .{
        .media_value = "audio",
        .text = "",
    };

    try std.testing.expectError(
        Error.ZixWebrtc_SdpSessionSection_Malformed,
        section.mediaLine(),
    );
}

test "zix webrtc sdp: session Section, a port past 65535 is refused" {
    const section: Self = .{
        .media_value = "audio 65536 UDP/TLS/RTP/SAVPF 111",
        .text = "",
    };

    try std.testing.expectError(Error.ZixWebrtc_SdpSessionSection_BadPort, section.mediaLine());
}

