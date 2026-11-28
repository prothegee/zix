//! ZIX fix ConnArgs
//!
//! ### file: src/zix/tcp/fix/ConnArgs.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Everything one accepted FIX connection needs to be served, passed by value
//! to the task that serves it.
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
const ServeOpts = @import("ServeOpts.zig");

// --------------------------------------------------------- //
// Fields:

/// Io backend of the server.
io: std.Io,
/// The accepted connection. serveConn owns and closes it.
stream: std.Io.net.Stream,
/// Our SenderCompID.
comp_id: []const u8,
/// Serving knobs shared by every connection of the server.
opts: ServeOpts,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const builtin = @import("builtin");

/// Placeholder fd: Windows descriptors are handles, POSIX ones are ints.
const TEST_FD: std.posix.fd_t = if (builtin.target.os.tag == .windows)
    std.os.windows.INVALID_HANDLE_VALUE
else
    -1;

test "zix fix: ConnArgs, keeps the connection and comp_id" {
    const args: Self = .{
        .io = std.testing.io,
        .stream = .{
            .socket = .{
                .handle = TEST_FD,
                .address = .{ .ip4 = .loopback(0) },
            },
        },
        .comp_id = "ZIX",
        .opts = .{ .heartbeat_timeout_ms = 500 },
    };

    try std.testing.expectEqual(TEST_FD, args.stream.socket.handle);
    try std.testing.expectEqualStrings("ZIX", args.comp_id);
    try std.testing.expectEqual(@as(u32, 500), args.opts.heartbeat_timeout_ms);
}

