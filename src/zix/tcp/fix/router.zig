//! ZIX fix router
//!
//! ### file: src/zix/tcp/fix/router.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Comptime router of FIX application messages: maps a MsgType (tag 35) to a
//! handler, usable as the server HandlerFn.
//!
//! ### note:
//!
//! Session messages (Logon, Logout, Heartbeat, TestRequest) never reach the
//! router. A route timeout tightens the server-wide deadline, never widens it.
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
const clock = @import("clock.zig");
const HandlerFn = @import("handler.zig").HandlerFn;
const Request = @import("Request.zig");
const Response = @import("Response.zig");
const Context = @import("Context.zig");

// --------------------------------------------------------- //
// Private:

/// Apply a route timeout: the earlier of the current deadline and now + ms.
fn tightenDeadline(ctx: *Context, timeout_ms: u32) void {
    if (timeout_ms == 0) return;

    const route_deadline = clock.wallClockNs() +| @as(u64, timeout_ms) * std.time.ns_per_ms;
    const current = ctx.deadline_ns orelse route_deadline;
    ctx.deadline_ns = @min(current, route_deadline);
}

// --------------------------------------------------------- //
// Public:

/// One route: a MsgType and the handler that serves it.
pub const Route = struct {
    /// MsgType value (tag 35) to match, e.g. zix.Fix.MsgType.NewOrderSingle.
    msg_type: []const u8,
    /// Handler of a matching message.
    handler: HandlerFn,
    /// Handler timeout in milliseconds. 0 keeps the server handler_timeout_ms.
    timeout_ms: u32 = 0,
};

/// Build a router type over a comptime route table.
///
/// Usage:
/// ```zig
/// const router = zix.Fix.Router(&[_]zix.Fix.Route{
///     .{
///         .msg_type = zix.Fix.MsgType.NewOrderSingle,
///         .handler = handleOrder,
///     },
/// });
///
/// var server = try zix.Fix.Server.init(router.dispatch, config);
/// ```
///
/// Param:
/// routes - comptime []const Route (route table, first match wins)
///
/// Return:
/// - type (with route_slice and dispatch)
pub fn Router(comptime routes: []const Route) type {
    return struct {
        /// The comptime route table, readable at runtime.
        pub const route_slice: []const Route = routes;

        /// Call the handler of the first route matching the MsgType. A
        /// message with no MsgType or no matching route is ignored.
        pub fn dispatch(req: *Request, res: *Response, ctx: *Context) anyerror!void {
            const msgtype = req.getField(.MsgType) orelse return;

            inline for (routes) |route| {
                if (std.mem.eql(u8, msgtype, route.msg_type)) {
                    tightenDeadline(ctx, route.timeout_ms);

                    return route.handler(req, res, ctx);
                }
            }
        }
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const builtin = @import("builtin");
const Field = @import("Field.zig");

/// Placeholder fd: Windows descriptors are handles, POSIX ones are ints.
const TEST_FD: std.posix.fd_t = if (builtin.target.os.tag == .windows)
    std.os.windows.INVALID_HANDLE_VALUE
else
    -1;

/// Calls seen by testCountingHandler.
var test_calls: u32 = 0;

fn testCountingHandler(_: *Request, _: *Response, _: *Context) anyerror!void {
    test_calls += 1;
}

fn testNoop(_: *Request, _: *Response, _: *Context) anyerror!void {}

fn testContext(seq: *u32, deadline_ns: ?u64) Context {
    return .{
        .sender_comp_id = "CLIENT",
        .target_comp_id = "SERVER",
        .deadline_ns = deadline_ns,
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        ._fd = TEST_FD,
        ._seq_out = seq,
    };
}

fn testResponse(ctx: *const Context) Response {
    return .{
        .sender_comp_id = ctx.sender_comp_id,
        .target_comp_id = ctx.target_comp_id,
        ._fd = ctx._fd,
        ._seq_out = ctx._seq_out,
        ._io = ctx.io,
    };
}

/// Dispatch one message of msgtype through router and return the context.
fn testDispatch(comptime router: type, msgtype: []const u8, deadline_ns: ?u64) !Context {
    var seq: u32 = 1;
    var ctx = testContext(&seq, deadline_ns);
    const fields = [_]Field{
        .{
            .tag = .MsgType,
            .value = msgtype,
        },
    };
    var req: Request = .{ .fields = &fields };
    var res = testResponse(&ctx);

    try router.dispatch(&req, &res, &ctx);

    return ctx;
}

test "zix fix: router, dispatch calls the matching handler" {
    const router = Router(&[_]Route{
        .{
            .msg_type = "D",
            .handler = testCountingHandler,
        },
    });
    test_calls = 0;

    _ = try testDispatch(router, "D", null);

    try std.testing.expectEqual(@as(u32, 1), test_calls);
}

test "zix fix: router, no match leaves the handler uncalled" {
    const router = Router(&[_]Route{
        .{
            .msg_type = "D",
            .handler = testCountingHandler,
        },
    });
    test_calls = 0;

    _ = try testDispatch(router, "F", null);

    try std.testing.expectEqual(@as(u32, 0), test_calls);
}

test "zix fix: router, a message without MsgType is ignored" {
    const router = Router(&[_]Route{
        .{
            .msg_type = "D",
            .handler = testCountingHandler,
        },
    });
    test_calls = 0;

    var seq: u32 = 1;
    var ctx = testContext(&seq, null);
    var req: Request = .{ .fields = &.{} };
    var res = testResponse(&ctx);
    try router.dispatch(&req, &res, &ctx);

    try std.testing.expectEqual(@as(u32, 0), test_calls);
}

test "zix fix: router, route_slice exposes the table" {
    const router = Router(&[_]Route{
        .{
            .msg_type = "D",
            .handler = testNoop,
        },
        .{
            .msg_type = "F",
            .handler = testNoop,
            .timeout_ms = 500,
        },
    });

    try std.testing.expectEqual(@as(usize, 2), router.route_slice.len);
    try std.testing.expectEqual(@as(u32, 500), router.route_slice[1].timeout_ms);
}

test "zix fix: router, route timeout sets a deadline" {
    const router = Router(&[_]Route{
        .{
            .msg_type = "D",
            .handler = testNoop,
            .timeout_ms = 100,
        },
    });

    const ctx = try testDispatch(router, "D", null);

    try std.testing.expect(ctx.deadline_ns != null);
}

test "zix fix: router, route without a timeout keeps no deadline" {
    const router = Router(&[_]Route{
        .{
            .msg_type = "D",
            .handler = testNoop,
        },
    });

    const ctx = try testDispatch(router, "D", null);

    try std.testing.expect(ctx.deadline_ns == null);
}

test "zix fix: router, route timeout tightens a wider deadline" {
    const router = Router(&[_]Route{
        .{
            .msg_type = "D",
            .handler = testNoop,
            .timeout_ms = 50,
        },
    });
    const server_deadline = clock.wallClockNs() + 10 * std.time.ns_per_s;

    const ctx = try testDispatch(router, "D", server_deadline);

    try std.testing.expect(ctx.deadline_ns.? < server_deadline);
}

test "zix fix: router, route timeout never widens a tighter deadline" {
    const router = Router(&[_]Route{
        .{
            .msg_type = "D",
            .handler = testNoop,
            .timeout_ms = 60_000,
        },
    });

    const ctx = try testDispatch(router, "D", 1);

    try std.testing.expectEqual(@as(?u64, 1), ctx.deadline_ns);
}

