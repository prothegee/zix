//! ZIX Fix
//!
//! ### file: src/zix/tcp/fix/Fix.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Zix Fix namespace: the FIX 4.x session server, its wire helpers, and the
//! handler contract.
//!
//! ### note:
//!
//! The FIX client lives in the client plan and is not exported here yet.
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
const wire = @import("wire.zig");
const parser = @import("parser.zig");
const checksum = @import("checksum.zig");
const router = @import("router.zig");

// --------------------------------------------------------- //
// Public:

/// FIX session server, echo by default or routed through a handler.
///
/// Usage:
/// ```zig
/// var server = try zix.Fix.Server.init(null, .{
///     .io = io,
///     .ip = "0.0.0.0",
///     .port = 9048,
///     .comp_id = "ZIX",
///     .dispatch_model = .ASYNC,
/// });
/// defer server.deinit();
///
/// try server.run();
/// ```
pub const Server = @import("Server.zig");

/// Server config: address, CompID, dispatch model, workers, timeouts, logger.
pub const ServerConfig = @import("Config.zig");

/// Connection dispatch model.
pub const DispatchModel = @import("../../shared/dispatch.zig").Model;

/// Standard FIX tag numbers, non-exhaustive.
pub const Tag = @import("tag.zig").Tag;

/// MsgType (tag 35) values.
pub const MsgType = @import("msg_type.zig");

/// One parsed field: tag and value.
pub const Field = @import("Field.zig");

/// One field to build: tag and value.
pub const BuildField = @import("BuildField.zig");

pub const SOH = wire.SOH;
pub const VERSION = wire.VERSION;
pub const MAX_FIELDS = wire.MAX_FIELDS;
pub const MAX_MSG_SIZE = wire.MAX_MSG_SIZE;

pub const findMessageEnd = parser.findMessageEnd;
pub const parseFields = parser.parseFields;
pub const getField = parser.getField;
pub const computeChecksum = checksum.computeChecksum;
pub const verifyChecksum = checksum.verifyChecksum;
pub const buildMessage = @import("builder.zig").buildMessage;

/// Per-connection serving knobs of serveConn.
pub const ServeOpts = @import("ServeOpts.zig");

/// Serve one FIX session on an accepted stream.
pub const serveConn = @import("serve.zig").serveConn;

/// Application handler type: fn (req, res, ctx) anyerror!void.
pub const HandlerFn = @import("handler.zig").HandlerFn;

pub const Route = router.Route;
pub const Router = router.Router;
pub const Request = @import("Request.zig");
pub const Response = @import("Response.zig");
pub const Context = @import("Context.zig");

/// Wall-clock nanoseconds since the Unix epoch, the base of handler deadlines.
pub const wallClockNs = @import("clock.zig").wallClockNs;

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

fn probeHandler(_: *@This().Request, _: *@This().Response, _: *@This().Context) anyerror!void {}

test "zix fix: Fix, exposes the server" {
    try std.testing.expect(@hasDecl(@This().Server, "init"));
    try std.testing.expect(@hasDecl(@This().Server, "run"));
    try std.testing.expect(@hasDecl(@This().Server, "deinit"));
}

test "zix fix: Fix, ServerConfig is the Config record" {
    try std.testing.expect(@This().ServerConfig == @import("Config.zig"));
}

test "zix fix: Fix, DispatchModel is the shared model" {
    try std.testing.expect(@This().DispatchModel == @import("../../shared/dispatch.zig").Model);
}

test "zix fix: Fix, wire constants keep their values" {
    try std.testing.expectEqual(@as(u8, 0x01), @This().SOH);
    try std.testing.expectEqualStrings("FIX.4.2", @This().VERSION);
    try std.testing.expectEqual(@as(usize, 64), @This().MAX_FIELDS);
    try std.testing.expectEqual(@as(usize, 8192), @This().MAX_MSG_SIZE);
}

test "zix fix: Fix, Tag keeps the standard numbers" {
    try std.testing.expectEqual(@as(u16, 35), @intFromEnum(@This().Tag.MsgType));
    try std.testing.expectEqual(@as(u16, 11), @intFromEnum(@This().Tag.ClOrdID));
}

test "zix fix: Fix, MsgType keeps the tag 35 strings" {
    try std.testing.expectEqualStrings("A", @This().MsgType.Logon);
    try std.testing.expectEqualStrings("D", @This().MsgType.NewOrderSingle);
}

test "zix fix: Fix, built message parses back" {
    var buf: [@This().MAX_MSG_SIZE]u8 = undefined;
    const heartbeat = @This().MsgType.Heartbeat;
    const len = try @This().buildMessage(&buf, "ZIX", "PEER", 1, heartbeat, &.{});

    try std.testing.expectEqual(len, @This().findMessageEnd(buf[0..len]).?);
    try std.testing.expect(@This().verifyChecksum(buf[0..len]));

    var fields: [@This().MAX_FIELDS]@This().Field = undefined;
    const count = try @This().parseFields(buf[0..len], &fields);
    const msgtype = @This().getField(fields[0..count], .MsgType).?;

    try std.testing.expectEqualStrings("0", msgtype);
    try std.testing.expect(@This().computeChecksum(buf[0..4]) < 256);
}

test "zix fix: Fix, HandlerFn takes the request trio" {
    const handler: @This().HandlerFn = probeHandler;

    try std.testing.expect(handler == &probeHandler);
}

test "zix fix: Fix, Router builds a dispatch over Route" {
    const routes = @This().Router(&[_]@This().Route{
        .{
            .msg_type = @This().MsgType.NewOrderSingle,
            .handler = probeHandler,
        },
    });
    const handler: @This().HandlerFn = routes.dispatch;

    try std.testing.expect(handler == &routes.dispatch);
}

test "zix fix: Fix, serveConn and ServeOpts are exported" {
    try std.testing.expect(@This().serveConn == @import("serve.zig").serveConn);
    try std.testing.expect(@This().ServeOpts == @import("ServeOpts.zig"));
}

test "zix fix: Fix, wallClockNs is after 2020" {
    try std.testing.expect(@This().wallClockNs() > 1_577_836_800 * std.time.ns_per_s);
}

test "zix fix: Fix, has no Client yet" {
    try std.testing.expect(!@hasDecl(@This(), "Client"));
}

test "zix fix: Fix, Server init rejects a zero port" {
    const result = @This().Server.init(null, .{
        .io = std.testing.io,
        .ip = "127.0.0.1",
        .port = 0,
        .comp_id = "ZIX",
        .dispatch_model = .ASYNC,
    });

    try std.testing.expectError(@This().Server.Error.ZixFix_Server_PortNotConfigured, result);
}

