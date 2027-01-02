//! ZIX Webrtc handler
//!
//! ### file: src/zix/udp/webrtc/handler.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The application handler type.
//!
//! ### note:
//!
//! A handler reaches data channels and nothing else. The socket, the DTLS session, and the
//! peer table are driven by the engine loop in one order, so none of them is reachable here.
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
const Context = @import("Context.zig");
const Event = @import("event.zig").Event;

// --------------------------------------------------------- //
// Public:

/// The application event handler, baked into the server type at comptime.
///
/// Param:
/// event - Event (what happened, a message payload is borrowed for the call)
/// ctx - *Context (what the handler answers through)
pub const HandlerFn = *const fn (event: Event, ctx: *Context) anyerror!void;

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn testNoop(_: Event, _: *Context) !void {}

fn testFailing(_: Event, _: *Context) !void {
    return error.TestRefused;
}

test "zix webrtc: handler, HandlerFn takes an event and a context" {
    const handler: HandlerFn = testNoop;

    try std.testing.expect(handler == &testNoop);
}

test "zix webrtc: handler, HandlerFn carries any handler error" {
    const handler: HandlerFn = testFailing;
    var ctx: Context = undefined;

    try std.testing.expectError(error.TestRefused, handler(.{ .CHANNEL_OPEN = 1 }, &ctx));
}

