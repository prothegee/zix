//! ZIX example udp tickrate server
//!
//! ### file: examples/udp_server_tickrate.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Game-server-like UDP example: clients send their state at any time, a fixed
//! tick loop sends a world snapshot to every client once per tick.
//!
//! ### note:
//!
//! The receive path is zix.Udp.Raw, the tick loop is this example's own
//! concurrent task. Both share the registry under a mutex, the tick loop holds
//! it only while copying the slots, never while sending. Run two or more
//! udp_client_tickrate instances with distinct --bind-port values.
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

/// Wire packet, the same definition as the client.
const Packet = extern struct {
    id: [16]u8,
    packet_type: i32,
    register: u32,
    position: [3]f64,
};

const IP: []const u8 = "127.0.0.1";
const PORT: u16 = 9034;
/// Snapshots per second, 64 and 128 are common rates.
const DEFAULT_TICKRATE: u32 = 64;
/// One slot per client, a full registry drops new senders.
const MAX_CLIENTS: usize = 64;
/// Silence in milliseconds before a slot is freed.
const CONN_TIMEOUT_MS: i64 = 5000;

/// One client: its address and latest state.
const ClientSlot = struct {
    used: bool = false,
    addr: std.Io.net.IpAddress = undefined,
    state: [@sizeOf(Packet)]u8 = undefined,
    last_seen: std.Io.Clock.Timestamp = undefined,
};

/// Shared by the handler and the tick task. io and tick_ns are set in main
/// before the server runs.
const World = struct {
    mutex: std.Io.Mutex = .init,
    slots: [MAX_CLIENTS]ClientSlot = @splat(.{}),
    io: std.Io = undefined,
    tick_ns: u64 = 0,
};

var g_world: World = .{};

// --------------------------------------------------------- //

/// Store the sender's latest state. Nothing is sent here, the tick loop is
/// the only sender. A datagram that is not Packet-sized is dropped.
fn handler(datagram: []const u8, peer: *const std.Io.net.IpAddress, _: *zix.Udp.Sink) void {
    if (datagram.len != @sizeOf(Packet)) return;

    const now = std.Io.Clock.Timestamp.now(g_world.io, .awake);

    g_world.mutex.lockUncancelable(g_world.io);
    defer g_world.mutex.unlock(g_world.io);

    for (&g_world.slots) |*slot| {
        if (!slot.used or !slot.addr.eql(peer)) continue;

        @memcpy(&slot.state, datagram);
        slot.last_seen = now;

        return;
    }

    for (&g_world.slots) |*slot| {
        if (slot.used) continue;

        slot.used = true;
        slot.addr = peer.*;
        slot.last_seen = now;
        @memcpy(&slot.state, datagram);

        return;
    }
}

const TickServer = zix.Udp.Raw(handler);

/// Every tick: drop silent clients, copy the live slots under the lock, then
/// send every state to every client outside it. socket is the tick loop's own
/// send socket, the server does not expose its receive socket.
fn tickLoop(io: std.Io, socket: std.Io.net.Socket) void {
    var receivers: [MAX_CLIENTS]std.Io.net.IpAddress = undefined;
    var states: [MAX_CLIENTS][@sizeOf(Packet)]u8 = undefined;
    const tick = std.Io.Duration.fromNanoseconds(@intCast(g_world.tick_ns));

    while (true) {
        std.Io.sleep(io, tick, .awake) catch |err| switch (err) {
            error.Canceled => return,
        };

        const now = std.Io.Clock.Timestamp.now(io, .awake);

        var count: usize = 0;
        g_world.mutex.lockUncancelable(io);
        for (&g_world.slots) |*slot| {
            if (!slot.used) continue;

            const silent = std.Io.Clock.Timestamp.durationTo(slot.last_seen, now);
            if (silent.raw.toMilliseconds() >= CONN_TIMEOUT_MS) {
                slot.used = false;

                continue;
            }

            receivers[count] = slot.addr;
            states[count] = slot.state;
            count += 1;
        }
        g_world.mutex.unlock(io);

        for (receivers[0..count]) |*receiver| {
            for (states[0..count]) |*state| {
                socket.send(io, receiver, state) catch |err| switch (err) {
                    // A lost snapshot is replaced by the next tick.
                    else => {},
                };
            }
        }
    }
}

/// Read --tickrate. A missing, zero, or bad value keeps DEFAULT_TICKRATE.
fn parseTickrate(args: std.process.Args) u32 {
    // The std argument iterator needs an allocator on Windows and WASI.
    if (comptime builtin.os.tag == .windows or builtin.os.tag == .wasi) {
        return DEFAULT_TICKRATE;
    }

    var iterator = std.process.Args.Iterator.init(args);
    _ = iterator.skip();

    while (iterator.next()) |arg| {
        if (!std.mem.eql(u8, arg, "--tickrate")) continue;

        const value = iterator.next() orelse return DEFAULT_TICKRATE;
        const parsed = std.fmt.parseInt(u32, value, 10) catch |err| switch (err) {
            else => return DEFAULT_TICKRATE,
        };

        return if (parsed == 0) DEFAULT_TICKRATE else parsed;
    }

    return DEFAULT_TICKRATE;
}

// --------------------------------------------------------- //

// Usage (every flag optional, --ip and --port are read by the server,
// --tickrate by this example):
// zig build zix-example-udp_server_tickrate
// ./zig-out/bin/zix-example-udp_server_tickrate-<triplet>-<mode> --tickrate 128
pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const tickrate = parseTickrate(init.minimal.args);

    var server = try TickServer.init(.{
        .io = io,
        .allocator = std.heap.smp_allocator,
        .ip = IP,
        .port = PORT,
        .allow_args = true,
        .dispatch_model = .ASYNC,
    }, init.minimal.args);
    defer server.deinit();

    g_world.io = io;
    g_world.tick_ns = 1_000_000_000 / @as(u64, tickrate);

    // Port 0: the kernel picks the source port. Clients do not filter by
    // source, so the snapshots reach them.
    const send_addr = try std.Io.net.IpAddress.parse(server.config.ip, 0);
    const send_socket = try send_addr.bind(io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
    defer send_socket.close(io);

    var tick_task = try io.concurrent(tickLoop, .{ io, send_socket });
    defer tick_task.cancel(io);

    std.log.info("tickrate {d} (one snapshot every {d} ns)", .{ tickrate, g_world.tick_ns });

    try server.run();
}

