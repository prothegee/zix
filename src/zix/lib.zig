//! ZIX
//! Zero sIX; 06;
//! A network backend library written in zig.
//!
//! ### file: src/zix/lib.zig
//! 
//! ### author: Prana Ron
//! 
//! ---------------------------------------------------------
//! 
//! ### brief:
//! 
//! ZIX library entry: the version truth and the public module exports.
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
const builtin = @import("builtin");

// --------------------------------------------------------- //
// Private:

fn getVersionString() []const u8 {
    return std.fmt.comptimePrint("{d}.{d}.{d}{s}", .{
        VERSION.MAJOR,
        VERSION.MINOR,
        VERSION.PATCH,
        if (VERSION.RELEASE_CANDIDATE) |rc|
            std.fmt.comptimePrint("-rc{d}", .{rc})
        else
            "",
    });
}

// --------------------------------------------------------- //
// Public:

/// THE ONLY SOURCE OF TRUTH for Zig SEMVER for zix source code.
///
/// Note:
/// - Do not create in other place
pub const ZIG_SEMVER = struct {
    pub const MAJOR: usize = builtin.zig_version.major;
    pub const MINOR: usize = builtin.zig_version.minor;
    pub const PATCH: usize = builtin.zig_version.patch;
};

/// THE ONLY SOURCE OF TRUTH for ZIX SEMVER.
///
/// Note:
/// - Do not create in other place
pub const VERSION = struct {
    pub const MAJOR
        = @import("zix_options").zix_version_info.major;
    pub const MINOR
        = @import("zix_options").zix_version_info.minor;
    pub const PATCH
        = @import("zix_options").zix_version_info.patch;
    pub const RELEASE_CANDIDATE: ?usize
        = @import("zix_options").zix_version_info.release_candidate;
};

/// THE ONLY SOURCE OF TRUTH for ZIX string version.
///
/// Note:
/// - Do not create in other place
pub const VERSION_STRING = getVersionString();

/// ZIX Logger
pub const Logger = @import("logger/Logger.zig");

/// ZIX Channel
pub const Channel = @import("channel/Channel.zig");

/// ZIX Http1
pub const Http1 = @import("tcp/http1/Http1.zig");

/// ZIX Http2
pub const Http2 = @import("tcp/http2/Http2.zig");

/// ZIX Grpc
pub const Grpc = @import("tcp/http2/grpc/Grpc.zig");

/// ZIX Tcp
pub const Tcp = @import("tcp/Tcp.zig");

/// ZIX Fix
pub const Fix = @import("tcp/fix/Fix.zig");

/// ZIX Uds
pub const Uds = @import("uds/Uds.zig");

/// ZIX Udp
pub const Udp = @import("udp/Udp.zig");

/// ZIX Http3
pub const Http3 = @import("udp/http3/Http3.zig");

/// ZIX Webrtc
pub const Webrtc = @import("udp/webrtc/Webrtc.zig");

/// ZIX Utils
pub const utils = @import("utils/Utils.zig");

/// JZON, the JSON package, the same module as `@import("jzon")`
pub const jzon = @import("jzon");

/// TLZ, the TLS package, the same module as `@import("tlz")`
pub const tlz = @import("tlz");

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix: version, semver fields follow the compiler" {
    try std.testing.expectEqual(builtin.zig_version.major, ZIG_SEMVER.MAJOR);
    try std.testing.expectEqual(builtin.zig_version.minor, ZIG_SEMVER.MINOR);
    try std.testing.expectEqual(builtin.zig_version.patch, ZIG_SEMVER.PATCH);
}

test "zix: version, string is not empty" {
    try std.testing.expect(VERSION_STRING.len > 0);
}

test "zix: jzon, export carries the package version" {
    try std.testing.expect(jzon.VERSION_STRING.len > 0);
}

test "zix: jzon, export has the package semver fields" {
    try std.testing.expect(@hasDecl(jzon.VERSION, "MAJOR"));
}

test "zix: tlz, export carries the package version" {
    try std.testing.expect(tlz.VERSION_STRING.len > 0);
}

test "zix: tlz, export has the TLS server context" {
    try std.testing.expect(@hasDecl(tlz, "Context"));
}

test "zix: Http2, exports the h2c server" {
    try std.testing.expect(@hasDecl(Http2, "Server"));
    try std.testing.expect(@hasDecl(Http2.Server, "run"));
}

test "zix: Grpc, exports the gRPC server" {
    try std.testing.expect(@hasDecl(Grpc, "Server"));
    try std.testing.expect(@hasDecl(Grpc.Server, "init"));
}

test "zix: Tcp, exports the TCP server" {
    try std.testing.expect(@hasDecl(Tcp, "Server"));
    try std.testing.expect(@hasDecl(Tcp.Server, "init"));
}

test "zix: Fix, exports the FIX server and wire helpers" {
    try std.testing.expect(@hasDecl(Fix, "Server"));
    try std.testing.expect(@hasDecl(Fix.Server, "init"));
    try std.testing.expect(@hasDecl(Fix, "buildMessage"));
}

test "zix: Uds, exports the UDS server" {
    try std.testing.expect(@hasDecl(Uds, "Server"));
    try std.testing.expect(@hasDecl(Uds.Server, "init"));
}

test "zix: Udp, exports the typed and raw servers" {
    try std.testing.expect(@hasDecl(Udp, "Server"));
    try std.testing.expect(@hasDecl(Udp, "Raw"));
}

test "zix: Http3, exports the HTTP/3 server" {
    try std.testing.expect(@hasDecl(Http3, "Server"));
    try std.testing.expect(@hasDecl(Http3.Server, "run"));
}

test "zix: Webrtc, exports the WebRTC server" {
    try std.testing.expect(@hasDecl(Webrtc, "Server"));
    try std.testing.expect(@hasDecl(Webrtc.Server, "init"));
}

test "zix: utils, exports the compression facade" {
    try std.testing.expect(@hasDecl(utils.compression, "encode"));
    try std.testing.expect(@hasDecl(utils.compression, "Encoding"));
}

