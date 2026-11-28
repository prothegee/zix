//! ZIX example fix server
//!
//! ### file: examples/fix_server.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! FIX 4.2 session server example in echo mode: Logon, Heartbeat, TestRequest
//! and Logout are answered, every application message is echoed back.
//!
//! ### note:
//!
//! On Linux the sessions run on the io_uring ring (.URING), elsewhere on
//! .ASYNC. WORKERS 0 means one worker per CPU, .ASYNC ignores it.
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

const builtin = @import("builtin");

// --------------------------------------------------------- //

const IP: []const u8 = "0.0.0.0";
const PORT: u16 = 9048;
const COMP_ID: []const u8 = "ZIX";
const WORKERS: usize = 0;
const DISPATCH_MODEL: zix.Fix.DispatchModel =
    if (builtin.os.tag == .linux) .URING else .ASYNC;

// --------------------------------------------------------- //

// nc usage (a Logon, the server answers with its own Logon):
// printf '8=FIX.4.2\x019=48\x0135=A\x0149=CLIENT\x0156=ZIX\x0134=1\x01'\
// '52=20260520-00:00:00\x0110=196\x01' | nc -q 1 127.0.0.1 9048 | tr '\001' '|'
pub fn main(init: std.process.Init) !void {
    var server = try zix.Fix.Server.init(null, .{
        .io = init.io,
        .ip = IP,
        .port = PORT,
        .comp_id = COMP_ID,
        .workers = WORKERS,
        .dispatch_model = DISPATCH_MODEL,
    });
    defer server.deinit();

    try server.run();
}

