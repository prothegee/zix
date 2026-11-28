//! ZIX example fix server trading
//!
//! ### file: examples/fix_server_trading.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! FIX 4.2 broker example: routes NewOrderSingle and OrderCancelRequest to
//! handlers that append a JSON line to ORDERS_FILE and answer with an
//! ExecutionReport.
//!
//! ### note:
//!
//! The logger does not create its directory, so main creates LOG_DIR first.
//! Handlers can run at the same time, so the append is serialized by a mutex.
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
const zix = @import("zix");

// --------------------------------------------------------- //

const IP: []const u8 = "0.0.0.0";
const PORT: u16 = 9053;
const COMP_ID: []const u8 = "BROKER_ZIX";
const DISPATCH_MODEL: zix.Fix.DispatchModel = .ASYNC;
const CONN_TIMEOUT_MS: u32 = 60_000;
const HANDLER_TIMEOUT_MS: u32 = 200;
const ROUTE_TIMEOUT_MS: u32 = 500;

const LOG_DIR: []const u8 = "./logs";
const LOG_FILE: []const u8 = "fix_trading";
const ORDERS_FILE: []const u8 = "orders.jsonl";

const SECS_PER_DAY: u64 = 86_400;
const FALLBACK_TIMESTAMP: []const u8 = "1970-01-01T00:00:00Z";

// --------------------------------------------------------- //

var order_counter: std.atomic.Value(u32) = .init(1);
var orders_lock: std.Io.Mutex = .init;

fn isLeapYear(year: u64) bool {
    return (year % 4 == 0 and year % 100 != 0) or year % 400 == 0;
}

/// ISO 8601 UTC timestamp of the wall clock, e.g. 2026-05-20T09:30:00Z.
fn isoTimestamp(buf: []u8) []const u8 {
    const total_secs: u64 = zix.Fix.wallClockNs() / std.time.ns_per_s;
    const secs_of_day = total_secs % SECS_PER_DAY;
    var days = total_secs / SECS_PER_DAY;

    var year: u64 = 1970;
    while (true) {
        const year_days: u64 = if (isLeapYear(year)) 366 else 365;
        if (days < year_days) break;

        days -= year_days;
        year += 1;
    }

    const month_days = [_]u64{
        31,
        if (isLeapYear(year)) 29 else 28,
        31,
        30,
        31,
        30,
        31,
        31,
        30,
        31,
        30,
        31,
    };
    var month: u64 = 1;
    for (month_days) |count| {
        if (days < count) break;

        days -= count;
        month += 1;
    }

    return std.fmt.bufPrint(buf, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{
        year,
        month,
        days + 1,
        secs_of_day / 3600,
        (secs_of_day % 3600) / 60,
        secs_of_day % 60,
    }) catch |err| switch (err) {
        error.NoSpaceLeft => FALLBACK_TIMESTAMP,
    };
}

fn nextId() u32 {
    return order_counter.fetchAdd(1, .monotonic);
}

/// Append one JSON line to ORDERS_FILE. Best effort: a failed write keeps the
/// session alive, the ExecutionReport is still sent.
fn appendRecord(io: std.Io, record: []const u8) void {
    orders_lock.lockUncancelable(io);
    defer orders_lock.unlock(io);

    const file = std.Io.Dir.cwd().createFile(io, ORDERS_FILE, .{
        .truncate = false,
    }) catch |err| switch (err) {
        else => return,
    };
    defer file.close(io);

    const end = file.length(io) catch |err| switch (err) {
        else => return,
    };
    file.writePositionalAll(io, record, end) catch |err| switch (err) {
        else => return,
    };
    file.writePositionalAll(io, "\n", end + record.len) catch |err| switch (err) {
        else => return,
    };
}

fn sideLabel(side: []const u8) []const u8 {
    if (std.mem.eql(u8, side, "1")) return "buy";

    return "sell";
}

// --------------------------------------------------------- //

fn handleNewOrder(
    req: *zix.Fix.Request,
    res: *zix.Fix.Response,
    ctx: *zix.Fix.Context,
) anyerror!void {
    if (ctx.isExpired()) return;

    const cl_ord_id = req.getField(.ClOrdID) orelse return;
    const symbol = req.getField(.Symbol) orelse return;
    const side = req.getField(.Side) orelse return;
    const qty = req.getField(.OrderQty) orelse "0";
    const price = req.getField(.Price) orelse "0";
    const account = req.getField(.Account) orelse "UNKNOWN";

    const record_id = nextId();
    var order_id_buf: [20]u8 = undefined;
    const order_id = try std.fmt.bufPrint(&order_id_buf, "ORD-{d:0>6}", .{record_id});
    var exec_id_buf: [20]u8 = undefined;
    const exec_id = try std.fmt.bufPrint(&exec_id_buf, "EXEC-{d:0>6}", .{record_id});

    var ts_buf: [32]u8 = undefined;
    var rec_buf: [640]u8 = undefined;
    const record = try std.fmt.bufPrint(
        &rec_buf,
        "{{\"id\":{d},\"timestamp\":\"{s}\",\"account\":\"{s}\",\"sender\":\"{s}\"," ++
            "\"symbol\":\"{s}\",\"side\":\"{s}\",\"qty\":{s},\"price\":{s}," ++
            "\"cl_ord_id\":\"{s}\",\"order_id\":\"{s}\",\"status\":\"new\"}}",
        .{
            record_id,
            isoTimestamp(&ts_buf),
            account,
            ctx.sender_comp_id,
            symbol,
            sideLabel(side),
            qty,
            price,
            cl_ord_id,
            order_id,
        },
    );
    appendRecord(ctx.io, record);

    try res.sendMessage(zix.Fix.MsgType.ExecutionReport, &[_]zix.Fix.BuildField{
        .{
            .tag = .ClOrdID,
            .value = cl_ord_id,
        },
        .{
            .tag = .OrderID,
            .value = order_id,
        },
        .{
            .tag = .ExecID,
            .value = exec_id,
        },
        .{
            .tag = .ExecType,
            .value = "0",
        },
        .{
            .tag = .OrdStatus,
            .value = "0",
        },
        .{
            .tag = .Symbol,
            .value = symbol,
        },
        .{
            .tag = .Side,
            .value = side,
        },
        .{
            .tag = .OrderQty,
            .value = qty,
        },
        .{
            .tag = .Account,
            .value = account,
        },
    });
}

fn handleCancelOrder(
    req: *zix.Fix.Request,
    res: *zix.Fix.Response,
    ctx: *zix.Fix.Context,
) anyerror!void {
    if (ctx.isExpired()) return;

    const cl_ord_id = req.getField(.ClOrdID) orelse return;
    const orig_cl_ord_id = req.getField(.OrigClOrdID) orelse return;
    const symbol = req.getField(.Symbol) orelse return;
    const side = req.getField(.Side) orelse return;
    const account = req.getField(.Account) orelse "UNKNOWN";

    const record_id = nextId();
    var order_id_buf: [20]u8 = undefined;
    const order_id = try std.fmt.bufPrint(&order_id_buf, "ORD-{d:0>6}", .{record_id});
    var exec_id_buf: [20]u8 = undefined;
    const exec_id = try std.fmt.bufPrint(&exec_id_buf, "EXEC-{d:0>6}", .{record_id});

    var ts_buf: [32]u8 = undefined;
    var rec_buf: [640]u8 = undefined;
    const record = try std.fmt.bufPrint(
        &rec_buf,
        "{{\"id\":{d},\"timestamp\":\"{s}\",\"account\":\"{s}\",\"sender\":\"{s}\"," ++
            "\"symbol\":\"{s}\",\"side\":\"{s}\",\"orig_cl_ord_id\":\"{s}\"," ++
            "\"cl_ord_id\":\"{s}\",\"order_id\":\"{s}\",\"status\":\"cancelled\"}}",
        .{
            record_id,
            isoTimestamp(&ts_buf),
            account,
            ctx.sender_comp_id,
            symbol,
            sideLabel(side),
            orig_cl_ord_id,
            cl_ord_id,
            order_id,
        },
    );
    appendRecord(ctx.io, record);

    try res.sendMessage(zix.Fix.MsgType.ExecutionReport, &[_]zix.Fix.BuildField{
        .{
            .tag = .ClOrdID,
            .value = cl_ord_id,
        },
        .{
            .tag = .OrigClOrdID,
            .value = orig_cl_ord_id,
        },
        .{
            .tag = .OrderID,
            .value = order_id,
        },
        .{
            .tag = .ExecID,
            .value = exec_id,
        },
        .{
            .tag = .ExecType,
            .value = "4",
        },
        .{
            .tag = .OrdStatus,
            .value = "4",
        },
        .{
            .tag = .Symbol,
            .value = symbol,
        },
        .{
            .tag = .Side,
            .value = side,
        },
        .{
            .tag = .Account,
            .value = account,
        },
    });
}

// --------------------------------------------------------- //

const Routes = zix.Fix.Router(&[_]zix.Fix.Route{
    .{
        .msg_type = zix.Fix.MsgType.NewOrderSingle,
        .handler = handleNewOrder,
        .timeout_ms = ROUTE_TIMEOUT_MS,
    },
    .{
        .msg_type = zix.Fix.MsgType.OrderCancelRequest,
        .handler = handleCancelOrder,
        .timeout_ms = ROUTE_TIMEOUT_MS,
    },
});

pub fn main(init: std.process.Init) !void {
    try std.Io.Dir.cwd().createDirPath(init.io, LOG_DIR);

    var logger = try zix.Logger.init(std.heap.smp_allocator, .{
        .console = .ALWAYS,
        .save_path = LOG_DIR,
        .save_file = LOG_FILE,
        .save_min_level = .INFO,
    });
    defer {
        logger.flush();
        logger.deinit();
    }

    var server = try zix.Fix.Server.init(Routes.dispatch, .{
        .io = init.io,
        .ip = IP,
        .port = PORT,
        .comp_id = COMP_ID,
        .dispatch_model = DISPATCH_MODEL,
        .logger = &logger,
        .conn_timeout_ms = CONN_TIMEOUT_MS,
        .handler_timeout_ms = HANDLER_TIMEOUT_MS,
    });
    defer server.deinit();

    try server.run();
}

