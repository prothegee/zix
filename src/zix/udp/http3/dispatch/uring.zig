//! ZIX Http3 dispatch uring model
//!
//! ### file: src/zix/udp/http3/dispatch/uring.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! .URING model: one SO_REUSEPORT worker per CPU on its own io_uring, multishot
//! recvmsg when the kernel has buffer rings, one-shot slots otherwise. Linux
//! only.
//!
//! ### note:
//!
//! A worker without io_uring runs the epoll worker. Replies go out through the
//! double-buffered UringTx, submitted once per wake.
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
const linux = std.os.linux;
const IoUring = std.os.linux.IoUring;
const Config = @import("../Config.zig");
const Datagram = @import("../../datagram/Datagram.zig");
const RecvBatch = @import("../../datagram/RecvBatch.zig");
const UringTx = @import("UringTx.zig");
const WorkerCtx = @import("WorkerCtx.zig");
const WorkerState = @import("WorkerState.zig");
const address = @import("../../datagram/address.zig");
const cpu_affinity = @import("../../../multiplexers/cpu_affinity.zig");
const epoll = @import("epoll.zig");
const gso = @import("../../datagram/gso.zig");
const handler_mod = @import("../handler.zig");
const log = @import("../log.zig");
const maintenance = @import("../serve/maintenance.zig");
const recovery = @import("../quic/recovery.zig");
const respond = @import("../serve/respond.zig");
const reuseport = @import("../../../multiplexers/reuseport.zig");
const serve = @import("../serve/serve.zig");
const socket = @import("../../datagram/socket.zig");

const HandlerFn = handler_mod.HandlerFn;

// --------------------------------------------------------- //
// Private:

const IS_LINUX = builtin.target.os.tag == .linux;

/// Submission queue depth of one worker ring.
const RING_ENTRIES: u16 = 256;

/// One-shot recvmsg kept in flight, below RING_ENTRIES for the sends.
const RECV_SLOTS: usize = 192;

/// Completions reaped per wake.
const CQE_BATCH: usize = 256;

/// Provided buffers of the multishot recvmsg, a power of two.
const RING_BUFS: u16 = 256;

/// Buffer group ID of the provided buffers.
const BUF_GROUP: u16 = 1;

/// user_data of the multishot recvmsg.
const MULTISHOT_TAG: u64 = std.math.maxInt(u64);

/// user_data of the maintenance timeout, past both UringTx tags.
const TIMEOUT_TAG: u64 = UringTx.TAGS[1] + 1;

const RECVMSG_OUT_LEN: usize = @sizeOf(linux.io_uring_recvmsg_out);

/// Name space reserved per provided buffer: the full dual-stack peer.
const NAME_RESERVE: usize = @sizeOf(std.posix.sockaddr.in6);

/// Bound of one wait without a connection, so a stop is seen.
const WAIT_SECONDS: i64 = 1;

const SO_BUSY_POLL: u32 = 46;

/// The maintenance timeout, armed while the worker holds a connection.
const MAINTENANCE_TS: linux.kernel_timespec = .{
    .sec = 0,
    .nsec = @intCast(maintenance.MAINTENANCE_INTERVAL_US * std.time.ns_per_us),
};

fn workerCount(workers: usize) usize {
    if (workers != 0) return workers;

    return cpu_affinity.availableCpuCount();
}

fn setBusyPoll(fd: std.posix.socket_t, us: u32) void {
    if (us == 0) return;

    const value: c_int = @intCast(@min(us, std.math.maxInt(c_int)));
    std.posix.setsockopt(
        fd,
        linux.SOL.SOCKET,
        SO_BUSY_POLL,
        std.mem.asBytes(&value),
    ) catch |err| switch (err) {
        // Best effort: a kernel without SO_BUSY_POLL keeps sleeping normally.
        else => {},
    };
}

fn closeSockets(fds: []const std.posix.socket_t) void {
    for (fds) |fd| socket.close(fd);
}

fn bindFailed(
    config: Config,
    bound: []const std.posix.socket_t,
    err: socket.Error,
) Error {
    closeSockets(bound);
    log.logSystem(
        config,
        .ERROR,
        "could not bind {s}:{d} ({s})",
        .{
            config.ip,
            config.port,
            @errorName(err),
        },
    );

    return switch (err) {
        error.ZixUdp_Socket_ParseFailed => Error.ZixHttp3_Uring_ResolveFailed,
        error.ZixUdp_Socket_SocketFailed,
        error.ZixUdp_Socket_ReusePortFailed,
        error.ZixUdp_Socket_BindFailed,
        => Error.ZixHttp3_Uring_ListenFailed,
    };
}

fn bindGroup(config: Config, fds: []std.posix.socket_t) Error!void {
    for (fds, 0..) |*fd, bound| {
        fd.* = socket.open(config.ip, config.port, true) catch |err| {
            return bindFailed(config, fds[0..bound], err);
        };
        socket.setSocketBuffers(fd.*, config.socket_rcvbuf, config.socket_sndbuf);
    }
}

/// A ring with the best setup flags this kernel takes.
///
/// Note:
/// - Call it on the worker thread: SINGLE_ISSUER binds the ring to it.
fn initRing() ?IoUring {
    const flag_steps = [_]u32{
        linux.IORING_SETUP_SINGLE_ISSUER | linux.IORING_SETUP_DEFER_TASKRUN,
        linux.IORING_SETUP_COOP_TASKRUN,
        0,
    };

    for (flag_steps) |flags| {
        return IoUring.init(RING_ENTRIES, flags) catch |err| switch (err) {
            // This kernel refuses these flags, try the next step.
            else => continue,
        };
    }

    // No io_uring here: the caller runs the epoll worker.
    return null;
}

/// A free SQE, submitting the backlog and retrying once when the SQ is full.
fn getSqe(ring: *IoUring) ?*linux.io_uring_sqe {
    return ring.get_sqe() catch |err| switch (err) {
        error.SubmissionQueueFull => {
            _ = ring.submit() catch |submit_err| switch (submit_err) {
                else => return null,
            };

            return ring.get_sqe() catch |retry_err| switch (retry_err) {
                error.SubmissionQueueFull => null,
            };
        },
    };
}

/// Submit the staged SQEs and wait for one completion, bounded by
/// WAIT_SECONDS when the kernel supports it.
///
/// Return:
/// - true when the wait ended (completion, timeout, or signal)
/// - false when the ring itself failed
fn waitOnce(ring: *IoUring) bool {
    if ((ring.features & linux.IORING_FEAT_EXT_ARG) == 0) {
        _ = ring.submit_and_wait(1) catch |err| switch (err) {
            error.SignalInterrupt => return true,
            else => return false,
        };

        return true;
    }

    const submitted = ring.flush_sq();
    var deadline = linux.kernel_timespec{
        .sec = WAIT_SECONDS,
        .nsec = 0,
    };
    var wait_arg = linux.io_uring_getevents_arg{
        .sigmask = 0,
        .sigmask_sz = 0,
        .pad = 0,
        .ts = @intFromPtr(&deadline),
    };
    const ring_fd: u64 = @bitCast(@as(i64, ring.fd));
    const rc = linux.syscall6(
        .io_uring_enter,
        ring_fd,
        submitted,
        1,
        linux.IORING_ENTER_GETEVENTS | linux.IORING_ENTER_EXT_ARG,
        @intFromPtr(&wait_arg),
        @sizeOf(linux.io_uring_getevents_arg),
    );

    return switch (linux.errno(rc)) {
        // BUSY: the completion queue overflowed, reaping it clears that.
        .SUCCESS, .TIME, .INTR, .BUSY => true,
        else => false,
    };
}

/// Arm a one-shot recvmsg on slot of pool, tagged with the slot index.
fn armOneShot(ring: *IoUring, pool: *RecvBatch, slot: usize, fd: std.posix.socket_t) void {
    // recvmsg shrinks namelen to the peer it got, reset it per arm.
    pool.hdrs[slot].hdr.namelen = address.SOCKADDR_IN6_LEN;

    const sqe = getSqe(ring) orelse return;
    sqe.prep_recvmsg(fd, &pool.hdrs[slot].hdr, 0);
    sqe.user_data = slot;
}

/// Arm the multishot recvmsg on the provided buffer group.
fn armMultishot(ring: *IoUring, msg: *linux.msghdr, fd: std.posix.socket_t) void {
    const sqe = getSqe(ring) orelse return;
    sqe.prep_recvmsg_multishot(fd, msg, 0);
    sqe.flags |= linux.IOSQE_BUFFER_SELECT;
    sqe.buf_index = BUF_GROUP;
    sqe.user_data = MULTISHOT_TAG;
}

/// Arm the maintenance timeout while the worker holds a connection.
fn armTimeout(ring: *IoUring, armed: *bool, has_conns: bool) void {
    if (armed.* or !has_conns) return;

    _ = ring.timeout(TIMEOUT_TAG, &MAINTENANCE_TS, 0, 0) catch |err| switch (err) {
        // The SQ is full: the next wake retries.
        error.SubmissionQueueFull => return,
    };
    armed.* = true;
}

/// Parse one selected multishot buffer: the recvmsg_out header, the peer,
/// then the payload.
///
/// Param:
/// buf - []const u8 (selected buffer, cut to the completion byte count)
/// controllen - usize (control bytes reserved by the msghdr)
/// max_payload - usize (payload cap, config.max_recv_buf)
///
/// Return:
/// - Datagram (payload view into buf, and the sender)
/// - null when buf is too short or the peer address was cut
fn parseMultishot(buf: []const u8, controllen: usize, max_payload: usize) ?Datagram {
    if (buf.len < RECVMSG_OUT_LEN) return null;

    var out: linux.io_uring_recvmsg_out = undefined;
    @memcpy(std.mem.asBytes(&out), buf[0..RECVMSG_OUT_LEN]);
    if (out.namelen < NAME_RESERVE) return null;

    const payload_off = RECVMSG_OUT_LEN + NAME_RESERVE + controllen;
    const payload_len = @min(@as(usize, out.payloadlen), max_payload);
    if (payload_off + payload_len > buf.len) return null;

    var from: std.posix.sockaddr.in6 = undefined;
    @memcpy(std.mem.asBytes(&from), buf[RECVMSG_OUT_LEN..][0..NAME_RESERVE]);

    return .{
        .data = buf[payload_off..][0..payload_len],
        .from = from,
    };
}

/// End of one wake: run the maintenance sweep when due, then submit the
/// replies and swap the send buffer.
fn finishWake(
    ctx: *const WorkerCtx,
    state: *WorkerState,
    ring: *IoUring,
    tx: *UringTx,
    last_sweep_us: *u64,
) void {
    const now_us = recovery.nowUs();
    if (now_us -| last_sweep_us.* >= maintenance.MAINTENANCE_INTERVAL_US) {
        maintenance.sweepMaintenance(state.table, tx.active(), ctx.fd, ctx.config, now_us);
        last_sweep_us.* = now_us;
    }

    _ = tx.submitAndSwap(ring, ctx.fd);
}

/// Multishot loop until the group stops.
///
/// Note:
/// - Owns ring once the buffer ring registers, and closes it before the
///   buffers are freed.
///
/// Return:
/// - bool (false when the buffer ring cannot register, ring is left open)
fn runMultishot(
    handler: HandlerFn,
    ctx: *const WorkerCtx,
    state: *WorkerState,
    ring: *IoUring,
    tx: *UringTx,
) bool {
    const config = ctx.config;
    const buf_size = std.mem.alignForward(
        usize,
        RECVMSG_OUT_LEN + NAME_RESERVE + config.max_recv_buf,
        16,
    );

    const backing = config.allocator.alloc(u8, RING_BUFS * buf_size) catch |err| switch (err) {
        error.OutOfMemory => return false,
    };
    defer config.allocator.free(backing);

    const buf_ring = IoUring.setup_buf_ring(ring.fd, RING_BUFS, BUF_GROUP, .{
        .inc = false,
    }) catch |err| switch (err) {
        // Older kernel: the caller runs the one-shot loop.
        else => return false,
    };
    // Exit order: unregister the buffer ring, close the ring, free backing.
    defer ring.deinit();
    defer IoUring.free_buf_ring(ring.fd, buf_ring, RING_BUFS, BUF_GROUP);

    IoUring.buf_ring_init(buf_ring);
    const mask = IoUring.buf_ring_mask(RING_BUFS);
    for (0..RING_BUFS) |index| {
        const buf = backing[index * buf_size ..][0..buf_size];
        IoUring.buf_ring_add(buf_ring, buf, @intCast(index), mask, @intCast(index));
    }
    IoUring.buf_ring_advance(buf_ring, RING_BUFS);

    // Only reserves the name space per selected buffer, the kernel picks the
    // buffer. It must outlive the multishot.
    var msg = std.mem.zeroes(linux.msghdr);
    msg.namelen = NAME_RESERVE;
    armMultishot(ring, &msg, ctx.fd);

    log.logSystem(
        config,
        .INFO,
        "io_uring worker {d} up (multishot recvmsg, {d} buffers)",
        .{
            ctx.worker_id,
            RING_BUFS,
        },
    );

    var cqes: [CQE_BATCH]linux.io_uring_cqe = undefined;
    var timeout_armed = false;
    var last_sweep_us = recovery.nowUs();
    while (!ctx.stopped()) {
        armTimeout(ring, &timeout_armed, state.table.count > 0);
        if (!waitOnce(ring)) {
            ctx.failSetup();

            return true;
        }

        const reaped = ring.copy_cqes(&cqes, 0) catch |err| switch (err) {
            // Nothing reaped this round, the next wait retries.
            else => continue,
        };

        var rearm = false;
        for (cqes[0..reaped]) |cqe| {
            if (cqe.user_data == TIMEOUT_TAG) {
                timeout_armed = false;
                continue;
            }
            if (tx.reap(cqe.user_data)) continue;

            // The multishot ended (buffers ran out, or an error): re-arm.
            if (cqe.flags & linux.IORING_CQE_F_MORE == 0) rearm = true;

            const bid = cqe.buffer_id() catch |err| switch (err) {
                error.NoBufferSelected => continue,
            };
            const buf = backing[@as(usize, bid) * buf_size ..][0..buf_size];

            // Serve before the buffer goes back: the payload points into it.
            if (cqe.res > 0) {
                const used = @min(@as(usize, @intCast(cqe.res)), buf_size);
                const parsed = parseMultishot(buf[0..used], msg.controllen, config.max_recv_buf);
                if (parsed) |datagram| {
                    serve.serveDatagram(
                        handler,
                        state.table,
                        &state.pool,
                        &state.replies,
                        datagram,
                        tx.active(),
                        ctx.fd,
                        config,
                    );
                }
            }

            IoUring.buf_ring_add(buf_ring, buf, bid, mask, 0);
            IoUring.buf_ring_advance(buf_ring, 1);
        }
        if (rearm) armMultishot(ring, &msg, ctx.fd);

        finishWake(ctx, state, ring, tx, &last_sweep_us);
    }

    return true;
}

/// One-shot loop until the group stops: RECV_SLOTS recvmsg stay in flight,
/// each re-armed after its completion.
///
/// Note:
/// - Owns ring and closes it before the slot pool is freed.
fn runOneShot(
    handler: HandlerFn,
    ctx: *const WorkerCtx,
    state: *WorkerState,
    ring: *IoUring,
    tx: *UringTx,
) void {
    const config = ctx.config;

    var slots = RecvBatch.init(
        config.allocator,
        RECV_SLOTS,
        config.max_recv_buf,
    ) catch |err| switch (err) {
        error.ZixUdp_RecvBatch_OutOfMemory,
        error.ZixUdp_RecvBatch_RecvFailed,
        => {
            ring.deinit();
            ctx.failSetup();

            return;
        },
    };
    defer slots.deinit();
    defer ring.deinit();

    for (0..RECV_SLOTS) |slot| armOneShot(ring, &slots, slot, ctx.fd);

    log.logSystem(
        config,
        .INFO,
        "io_uring worker {d} up ({d} recv slots, one-shot)",
        .{
            ctx.worker_id,
            RECV_SLOTS,
        },
    );

    var cqes: [CQE_BATCH]linux.io_uring_cqe = undefined;
    var timeout_armed = false;
    var last_sweep_us = recovery.nowUs();
    while (!ctx.stopped()) {
        armTimeout(ring, &timeout_armed, state.table.count > 0);
        if (!waitOnce(ring)) {
            ctx.failSetup();

            return;
        }

        const reaped = ring.copy_cqes(&cqes, 0) catch |err| switch (err) {
            // Nothing reaped this round, the next wait retries.
            else => continue,
        };

        for (cqes[0..reaped]) |cqe| {
            if (cqe.user_data == TIMEOUT_TAG) {
                timeout_armed = false;
                continue;
            }
            if (tx.reap(cqe.user_data)) continue;
            if (cqe.user_data >= RECV_SLOTS) continue;

            const slot: usize = @intCast(cqe.user_data);

            // res <= 0 is an empty datagram or an error, re-armed either way.
            if (cqe.res > 0) {
                const len = @min(@as(usize, @intCast(cqe.res)), slots.slot_size);
                serve.serveDatagram(handler, state.table, &state.pool, &state.replies, .{
                    .data = slots.data[slot * slots.slot_size ..][0..len],
                    .from = slots.names[slot],
                }, tx.active(), ctx.fd, config);
            }

            armOneShot(ring, &slots, slot, ctx.fd);
        }

        finishWake(ctx, state, ring, tx, &last_sweep_us);
    }
}

/// One io_uring worker: serve ctx.fd until the group stops.
///
/// Note:
/// - Runs the epoll worker when io_uring is unavailable.
/// - Closes ctx.fd before it returns.
fn serveWorker(handler: HandlerFn, ctx: WorkerCtx) void {
    const config = ctx.config;

    cpu_affinity.pinToCpu(ctx.worker_id);

    var ring = initRing() orelse {
        log.logSystem(
            config,
            .WARN,
            "io_uring unavailable: worker {d} falls back to epoll",
            .{ctx.worker_id},
        );
        epoll.serveWorker(handler, ctx);

        return;
    };
    defer socket.close(ctx.fd);

    setBusyPoll(ctx.fd, config.busy_poll_us);

    var state = WorkerState.open(config) catch |err| switch (err) {
        error.ZixHttp3_WorkerState_OutOfMemory => {
            ring.deinit();
            ctx.failSetup();

            return;
        },
    };
    defer state.close(config);

    var tx = UringTx.init(
        config.allocator,
        config.send_batch,
        serve.sendBufBytes(config),
    ) catch |err| switch (err) {
        error.ZixHttp3_UringTx_OutOfMemory => {
            ring.deinit();
            ctx.failSetup();

            return;
        },
    };
    defer tx.deinit();

    tx.setGso(config.gso_enabled and gso.probe(ctx.fd));

    // Both loops close the ring before the send buffers are freed.
    if (!runMultishot(handler, &ctx, &state, &ring, &tx)) {
        runOneShot(handler, &ctx, &state, &ring, &tx);
    }

    log.logSystem(
        config,
        .INFO,
        "uring worker {d}: {d} requests served",
        .{
            ctx.worker_id,
            respond.tl_requests_served,
        },
    );
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The target is not Linux
    ZixHttp3_Uring_DispatchModelUnsupported,
    /// config.ip is not an IP address
    ZixHttp3_Uring_ResolveFailed,
    /// bind of one worker socket failed
    ZixHttp3_Uring_ListenFailed,
    /// No memory for the socket or thread tables
    ZixHttp3_Uring_OutOfMemory,
    /// A worker thread could not start
    ZixHttp3_Uring_SpawnFailed,
    /// A worker failed to set up or run its loop
    ZixHttp3_Uring_SetupFailed,
};

/// Run one io_uring worker per CPU, or per config.workers when non-zero.
///
/// Note:
/// - Every socket binds here, in worker order, before any worker starts.
/// - A worker without io_uring runs the epoll worker on its socket.
///
/// Param:
/// handler - HandlerFn (the application handler)
/// config - Config (server configuration)
///
/// Return:
/// - void when every worker stops cleanly
/// - Error.ZixHttp3_Uring_DispatchModelUnsupported when the target is not Linux
/// - Error.ZixHttp3_Uring_ResolveFailed when config.ip is not an IP address
/// - Error.ZixHttp3_Uring_ListenFailed when a worker socket cannot bind
/// - Error.ZixHttp3_Uring_OutOfMemory when the tables cannot be allocated
/// - Error.ZixHttp3_Uring_SpawnFailed when a worker thread cannot start
/// - Error.ZixHttp3_Uring_SetupFailed when a worker loop cannot set up or run
pub fn run(handler: HandlerFn, config: Config) Error!void {
    if (comptime !IS_LINUX) return Error.ZixHttp3_Uring_DispatchModelUnsupported;

    const allocator = config.allocator;
    const workers = workerCount(config.workers);

    const fds = allocator.alloc(std.posix.socket_t, workers) catch |err| switch (err) {
        error.OutOfMemory => return Error.ZixHttp3_Uring_OutOfMemory,
    };
    defer allocator.free(fds);

    try bindGroup(config, fds);

    if (config.reuseport_cbpf and !reuseport.attachCpuSteering(fds[0], workers)) {
        log.logSystem(
            config,
            .WARN,
            "reuseport_cbpf refused by the kernel, keeping the default hash",
            .{},
        );
    }

    const threads = allocator.alloc(std.Thread, workers) catch |err| switch (err) {
        error.OutOfMemory => {
            closeSockets(fds);

            return Error.ZixHttp3_Uring_OutOfMemory;
        },
    };
    defer allocator.free(threads);

    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);

    var spawned: usize = 0;
    while (spawned < workers) : (spawned += 1) {
        threads[spawned] = std.Thread.spawn(
            .{
                .stack_size = config.worker_stack_size_bytes,
            },
            serveWorker,
            .{
                handler,
                WorkerCtx{
                    .config = config,
                    .fd = fds[spawned],
                    .worker_id = spawned,
                    .stop = &stop,
                    .failed = &failed,
                },
            },
        ) catch |err| switch (err) {
            else => {
                stop.store(true, .release);
                closeSockets(fds[spawned..]);
                for (threads[0..spawned]) |thread| thread.join();

                log.logSystem(
                    config,
                    .ERROR,
                    "could not start worker {d} of {d} ({s})",
                    .{
                        spawned,
                        workers,
                        @errorName(err),
                    },
                );

                return Error.ZixHttp3_Uring_SpawnFailed;
            },
        };
    }

    log.logSystem(
        config,
        .INFO,
        "listening on {s}:{d} ({d} workers, SO_REUSEPORT + io_uring)",
        .{
            config.ip,
            config.port,
            workers,
        },
    );

    for (threads) |thread| thread.join();

    if (failed.load(.acquire)) return Error.ZixHttp3_Uring_SetupFailed;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const Context = @import("../Context.zig");
const Logger = @import("../../../logger/Logger.zig");
const Request = @import("../Request.zig");
const Response = @import("../Response.zig");

fn testNoop(_: *const Request, _: *Response, _: *Context) anyerror!void {}

fn testConfig(ip: []const u8, port: u16, logger: ?*Logger) Config {
    return .{
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        .ip = ip,
        .port = port,
        .dispatch_model = .URING,
        .logger = logger,
    };
}

/// Write one recvmsg_out header, a peer on `port`, and `payload` into buf.
fn testMultishotBuf(buf: []u8, namelen: u32, port: u16, payload: []const u8) usize {
    const out = linux.io_uring_recvmsg_out{
        .namelen = namelen,
        .controllen = 0,
        .payloadlen = @intCast(payload.len),
        .flags = 0,
    };
    @memcpy(buf[0..RECVMSG_OUT_LEN], std.mem.asBytes(&out));

    var peer = std.mem.zeroes(std.posix.sockaddr.in6);
    peer.family = linux.AF.INET6;
    peer.port = std.mem.nativeToBig(u16, port);
    @memcpy(buf[RECVMSG_OUT_LEN..][0..NAME_RESERVE], std.mem.asBytes(&peer));

    const payload_off = RECVMSG_OUT_LEN + NAME_RESERVE;
    @memcpy(buf[payload_off..][0..payload.len], payload);

    return payload_off + payload.len;
}

/// Start one worker on an ephemeral port, and stop it.
fn testWorkerStops(config: Config) !bool {
    const fd = try socket.open("127.0.0.1", 0, true);
    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);

    const thread = try std.Thread.spawn(.{}, serveWorker, .{
        testNoop,
        WorkerCtx{
            .config = config,
            .fd = fd,
            .worker_id = 0,
            .stop = &stop,
            .failed = &failed,
        },
    });
    stop.store(true, .release);
    thread.join();

    return failed.load(.acquire);
}

test "zix http3 dispatch: uring, workerCount keeps an explicit count" {
    try std.testing.expectEqual(@as(usize, 3), workerCount(3));
}

test "zix http3 dispatch: uring, RECV_SLOTS fits the ring" {
    try std.testing.expect(RECV_SLOTS < RING_ENTRIES);
}

test "zix http3 dispatch: uring, TIMEOUT_TAG collides with no other tag" {
    try std.testing.expect(TIMEOUT_TAG != UringTx.TAGS[0]);
    try std.testing.expect(TIMEOUT_TAG != UringTx.TAGS[1]);
    try std.testing.expect(TIMEOUT_TAG != MULTISHOT_TAG);
    try std.testing.expect(TIMEOUT_TAG >= RECV_SLOTS);
}

test "zix http3 dispatch: uring, MAINTENANCE_TS is the maintenance interval" {
    try std.testing.expectEqual(@as(isize, 5_000_000), MAINTENANCE_TS.nsec);
}

test "zix http3 dispatch: uring, parseMultishot recovers the peer and payload" {
    var buf: [256]u8 = @splat(0);
    const len = testMultishotBuf(&buf, NAME_RESERVE, 4242, "world");

    const parsed = parseMultishot(buf[0..len], 0, 1500).?;

    try std.testing.expectEqualStrings("world", parsed.data);
    try std.testing.expectEqual(@as(u16, 4242), std.mem.bigToNative(u16, parsed.from.port));
}

test "zix http3 dispatch: uring, parseMultishot with a cut peer address is null" {
    var buf: [256]u8 = @splat(0);
    const len = testMultishotBuf(&buf, 4, 4242, "world");

    try std.testing.expect(parseMultishot(buf[0..len], 0, 1500) == null);
}

test "zix http3 dispatch: uring, parseMultishot shorter than the header is null" {
    var buf: [256]u8 = @splat(0);

    try std.testing.expect(parseMultishot(buf[0..8], 0, 1500) == null);
}

test "zix http3 dispatch: uring, parseMultishot caps the payload at max_payload" {
    var buf: [256]u8 = @splat(0);
    const len = testMultishotBuf(&buf, NAME_RESERVE, 4242, "world");

    try std.testing.expectEqualStrings("wor", parseMultishot(buf[0..len], 0, 3).?.data);
}

test "zix http3 dispatch: uring, run with a non-IP address is ResolveFailed" {
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    const config = testConfig("not-an-ip", 9063, &logger);

    try std.testing.expectError(Error.ZixHttp3_Uring_ResolveFailed, run(testNoop, config));
}

test "zix http3 dispatch: uring, run on a non-local address is ListenFailed" {
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig("203.0.113.1", 9063, &logger);
    config.workers = 2;

    try std.testing.expectError(Error.ZixHttp3_Uring_ListenFailed, run(testNoop, config));
}

test "zix http3 dispatch: uring, serveWorker returns once stop is set" {
    try std.testing.expect(!try testWorkerStops(testConfig("127.0.0.1", 0, null)));
}

test "zix http3 dispatch: uring, serveWorker without memory fails setup" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{
        .fail_index = 0,
    });
    var config = testConfig("127.0.0.1", 0, null);
    config.allocator = failing.allocator();

    try std.testing.expect(try testWorkerStops(config));
}

