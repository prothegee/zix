//! ZIX Udp dispatch uring model
//!
//! ### file: src/zix/udp/dispatch/uring.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! Raw .URING model: one SO_REUSEPORT worker per CPU, each driving an
//! io_uring completion loop. Multishot recvmsg on a provided buffer ring,
//! one-shot recvmsg slots when the buffer ring cannot register.
//!
//! ### note:
//!
//! A worker without io_uring (old kernel, seccomp, RLIMIT_MEMLOCK) runs the
//! epoll worker instead, so .URING never strands a core. The receive loops
//! close the ring before they free their buffers: an armed receive may still
//! write into them until the ring is gone. The stop flag is seen within
//! WAIT_SECONDS on Linux 5.11+ (IORING_FEAT_EXT_ARG), at the next datagram
//! before that.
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
const Datagram = @import("../datagram/Datagram.zig");
const HandlerFn = @import("../handler.zig").HandlerFn;
const RecvBatch = @import("../datagram/RecvBatch.zig");
const SendBatch = @import("../datagram/SendBatch.zig");
const WorkerCtx = @import("WorkerCtx.zig");
const address = @import("../datagram/address.zig");
const cpu_affinity = @import("../../multiplexers/cpu_affinity.zig");
const epoll = @import("epoll.zig");
const gso = @import("../datagram/gso.zig");
const log = @import("../log.zig");
const reuseport = @import("../../multiplexers/reuseport.zig");
const serve = @import("../serve.zig");
const socket = @import("../datagram/socket.zig");

// --------------------------------------------------------- //
// Private:

const IS_LINUX = builtin.target.os.tag == .linux;

/// Submission queue depth. The ring carries only receives, replies leave
/// through sendmmsg. A power of two, at least RECV_SLOTS.
const RING_ENTRIES: u16 = 256;

/// In-flight one-shot recvmsg submissions per worker.
const RECV_SLOTS: usize = 192;

/// Completions reaped per copy_cqes call.
const CQE_BATCH: usize = 256;

/// Provided buffers in the multishot buffer ring. A power of two.
const RING_BUFS: u16 = 256;

/// Provided buffer group id of the worker ring.
const BUF_GROUP: u16 = 1;

/// user_data of the multishot recvmsg, never a one-shot slot index.
const MULTISHOT_TAG: u64 = std.math.maxInt(u64);

/// Bytes the kernel puts first in each selected buffer.
const RECVMSG_OUT_LEN: usize = @sizeOf(linux.io_uring_recvmsg_out);

/// Bytes reserved for the peer address in each selected buffer.
const NAME_RESERVE: usize = @sizeOf(std.posix.sockaddr.in6);

/// Wait bound of one ring wait, so a worker sees the stop flag.
const WAIT_SECONDS: i64 = 1;

/// SO_BUSY_POLL, not named by std.os.linux.
const SO_BUSY_POLL: u32 = 46;

/// Worker count: config.workers, or one per available CPU when 0.
fn workerCount(workers: usize) usize {
    if (workers != 0) return workers;

    return cpu_affinity.availableCpuCount();
}

/// Spin up to us microseconds before the socket sleeps. 0 leaves it unset.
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

/// Map a socket error onto the same condition of this module.
fn socketError(err: socket.Error) Error {
    return switch (err) {
        error.ZixUdp_Socket_ParseFailed => Error.ZixUdp_Uring_ParseFailed,
        error.ZixUdp_Socket_SocketFailed => Error.ZixUdp_Uring_SocketFailed,
        error.ZixUdp_Socket_ReusePortFailed => Error.ZixUdp_Uring_ReusePortFailed,
        error.ZixUdp_Socket_BindFailed => Error.ZixUdp_Uring_BindFailed,
    };
}

/// Close the sockets bound so far, log the failed bind, map its error.
fn bindFailed(
    config: Config,
    bound: []const std.posix.socket_t,
    err: socket.Error,
) Error {
    closeSockets(bound);
    log.logSystem(
        config,
        .ERROR,
        "raw could not bind {s}:{d} ({s})",
        .{ config.ip, config.port, @errorName(err) },
    );

    return socketError(err);
}

/// Bind one SO_REUSEPORT socket per entry of fds, in worker order.
fn bindGroup(config: Config, fds: []std.posix.socket_t) Error!void {
    for (fds, 0..) |*fd, bound| {
        fd.* = socket.open(config.ip, config.port, true) catch |err| {
            return bindFailed(config, fds[0..bound], err);
        };
    }
}

/// Create the worker ring, stepping down from SINGLE_ISSUER + DEFER_TASKRUN
/// to COOP_TASKRUN to plain flags.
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

/// Parse one selected multishot buffer: the recvmsg_out header, the peer,
/// then the payload.
///
/// Note:
/// - The header and peer are copied into aligned locals, the buffer needs no
///   alignment.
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

/// Send the replies of one completion batch. UDP gives no delivery
/// guarantee: a failed flush drops the batch.
fn flushReplies(tx: *SendBatch, fd: std.posix.socket_t) void {
    tx.flush(fd) catch |err| switch (err) {
        error.ZixUdp_SendBatch_SendFailed,
        error.ZixUdp_SendBatch_OutOfMemory,
        => tx.reset(),
    };
}

/// Multishot loop until the group stops.
///
/// Note:
/// - Owns ring once the buffer ring registers, and closes it before the
///   buffers are freed.
///
/// Return:
/// - u64 (datagrams served)
/// - null when the buffer ring cannot register, ring is left open
fn runMultishot(
    comptime handler: HandlerFn,
    ctx: *const WorkerCtx,
    ring: *IoUring,
    tx: *SendBatch,
) ?u64 {
    const config = ctx.config;
    const buf_size = std.mem.alignForward(
        usize,
        RECVMSG_OUT_LEN + NAME_RESERVE + config.max_recv_buf,
        16,
    );

    const backing = config.allocator.alloc(u8, RING_BUFS * buf_size) catch |err| switch (err) {
        error.OutOfMemory => return null,
    };
    defer config.allocator.free(backing);

    const buf_ring = IoUring.setup_buf_ring(ring.fd, RING_BUFS, BUF_GROUP, .{
        .inc = false,
    }) catch |err| switch (err) {
        // Older kernel: the caller runs the one-shot loop.
        else => return null,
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

    // Only reserves the name space per selected buffer, the kernel picks
    // the buffer. It must outlive the multishot.
    var msg = std.mem.zeroes(linux.msghdr);
    msg.namelen = NAME_RESERVE;
    armMultishot(ring, &msg, ctx.fd);

    log.logSystem(
        config,
        .INFO,
        "raw io_uring worker {d} up (multishot recvmsg, {d} buffers)",
        .{ ctx.worker_id, RING_BUFS },
    );

    var served: u64 = 0;
    var cqes: [CQE_BATCH]linux.io_uring_cqe = undefined;
    while (!ctx.stopped()) {
        if (!waitOnce(ring)) {
            ctx.failSetup();

            return served;
        }

        const reaped = ring.copy_cqes(&cqes, 0) catch |err| switch (err) {
            // Nothing reaped this round, the next wait retries.
            else => continue,
        };

        var rearm = false;
        for (cqes[0..reaped]) |cqe| {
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
                    served += 1;
                    serve.serveDatagram(handler, datagram, tx, ctx.fd);
                }
            }

            IoUring.buf_ring_add(buf_ring, buf, bid, mask, 0);
            IoUring.buf_ring_advance(buf_ring, 1);
        }
        if (rearm) armMultishot(ring, &msg, ctx.fd);

        flushReplies(tx, ctx.fd);
    }

    return served;
}

/// One-shot loop until the group stops: RECV_SLOTS recvmsg stay in flight,
/// each re-armed after its completion.
///
/// Note:
/// - Owns ring and closes it before the slot pool is freed.
///
/// Return:
/// - u64 (datagrams served, 0 when the slot pool cannot be allocated)
fn runOneShot(
    comptime handler: HandlerFn,
    ctx: *const WorkerCtx,
    ring: *IoUring,
    tx: *SendBatch,
) u64 {
    const config = ctx.config;

    var pool = RecvBatch.init(
        config.allocator,
        RECV_SLOTS,
        config.max_recv_buf,
    ) catch |err| switch (err) {
        error.ZixUdp_RecvBatch_OutOfMemory,
        error.ZixUdp_RecvBatch_RecvFailed,
        => {
            ring.deinit();
            ctx.failSetup();

            return 0;
        },
    };
    defer pool.deinit();
    defer ring.deinit();

    for (0..RECV_SLOTS) |slot| armOneShot(ring, &pool, slot, ctx.fd);

    log.logSystem(
        config,
        .INFO,
        "raw io_uring worker {d} up ({d} recv slots, one-shot)",
        .{ ctx.worker_id, RECV_SLOTS },
    );

    var served: u64 = 0;
    var cqes: [CQE_BATCH]linux.io_uring_cqe = undefined;
    while (!ctx.stopped()) {
        if (!waitOnce(ring)) {
            ctx.failSetup();

            return served;
        }

        const reaped = ring.copy_cqes(&cqes, 0) catch |err| switch (err) {
            // Nothing reaped this round, the next wait retries.
            else => continue,
        };

        for (cqes[0..reaped]) |cqe| {
            if (cqe.user_data >= RECV_SLOTS) continue;

            const slot: usize = @intCast(cqe.user_data);

            // res <= 0 is an empty datagram or an error, re-armed either way.
            if (cqe.res > 0) {
                const len = @min(@as(usize, @intCast(cqe.res)), pool.slot_size);
                served += 1;
                serve.serveDatagram(handler, .{
                    .data = pool.data[slot * pool.slot_size ..][0..len],
                    .from = pool.names[slot],
                }, tx, ctx.fd);
            }

            armOneShot(ring, &pool, slot, ctx.fd);
        }

        flushReplies(tx, ctx.fd);
    }

    return served;
}

/// One io_uring worker: serve ctx.fd until the group stops.
///
/// Note:
/// - Runs the epoll worker when io_uring is unavailable.
/// - Closes ctx.fd before it returns.
fn serveWorker(comptime handler: HandlerFn, ctx: WorkerCtx) void {
    const config = ctx.config;

    cpu_affinity.pinToCpu(ctx.worker_id);

    var ring = initRing() orelse {
        log.logSystem(
            config,
            .WARN,
            "io_uring unavailable: raw worker {d} falls back to epoll",
            .{ctx.worker_id},
        );
        epoll.serveWorker(handler, ctx);

        return;
    };
    defer socket.close(ctx.fd);

    setBusyPoll(ctx.fd, config.busy_poll_us);

    const buf_bytes = config.send_batch * config.max_recv_buf;
    var tx = SendBatch.init(
        config.allocator,
        config.send_batch,
        buf_bytes,
    ) catch |err| switch (err) {
        error.ZixUdp_SendBatch_OutOfMemory,
        error.ZixUdp_SendBatch_SendFailed,
        => {
            ring.deinit();
            ctx.failSetup();

            return;
        },
    };
    defer tx.deinit();

    tx.gso = config.gso_enabled and gso.probe(ctx.fd);

    // Both loops close the ring.
    const served = runMultishot(handler, &ctx, &ring, &tx) orelse
        runOneShot(handler, &ctx, &ring, &tx);

    log.logSystem(
        config,
        .INFO,
        "uring worker {d}: {d} datagrams served",
        .{ ctx.worker_id, served },
    );
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// The target is not Linux
    ZixUdp_Uring_DispatchModelUnsupported,
    /// E.Q.: error.ZixUdp_Socket_ParseFailed
    ZixUdp_Uring_ParseFailed,
    /// E.Q.: error.ZixUdp_Socket_SocketFailed
    ZixUdp_Uring_SocketFailed,
    /// E.Q.: error.ZixUdp_Socket_ReusePortFailed
    ZixUdp_Uring_ReusePortFailed,
    /// E.Q.: error.ZixUdp_Socket_BindFailed
    ZixUdp_Uring_BindFailed,
    /// No memory for the socket or thread tables
    ZixUdp_Uring_OutOfMemory,
    /// A worker thread could not start
    ZixUdp_Uring_SpawnFailed,
    /// A worker failed to set up or run its loop
    ZixUdp_Uring_SetupFailed,
};

/// Run one io_uring worker per CPU, or per config.workers when non-zero.
///
/// Note:
/// - Every socket binds here, in worker order, before any worker starts.
/// - With config.reuseport_cbpf, a datagram goes to the worker of the CPU
///   that received it. A kernel that refuses it keeps the default hash.
///
/// Param:
/// handler - comptime HandlerFn (the raw handler)
/// config - Config (server configuration)
///
/// Return:
/// - void when every worker stops cleanly
/// - Error.ZixUdp_Uring_DispatchModelUnsupported when the target is not Linux
/// - Error.ZixUdp_Uring_ParseFailed when config.ip is not an IP address
/// - Error.ZixUdp_Uring_SocketFailed when a worker socket cannot be created
/// - Error.ZixUdp_Uring_ReusePortFailed when SO_REUSEPORT is refused
/// - Error.ZixUdp_Uring_BindFailed when a worker socket cannot bind
/// - Error.ZixUdp_Uring_OutOfMemory when the tables cannot be allocated
/// - Error.ZixUdp_Uring_SpawnFailed when a worker thread cannot start
/// - Error.ZixUdp_Uring_SetupFailed when a worker loop cannot set up or run
pub fn run(comptime handler: HandlerFn, config: Config) Error!void {
    if (comptime !IS_LINUX) return Error.ZixUdp_Uring_DispatchModelUnsupported;

    const allocator = config.allocator;
    const workers = workerCount(config.workers);

    const fds = allocator.alloc(std.posix.socket_t, workers) catch |err| switch (err) {
        error.OutOfMemory => return Error.ZixUdp_Uring_OutOfMemory,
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

            return Error.ZixUdp_Uring_OutOfMemory;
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
                    .{ spawned, workers, @errorName(err) },
                );

                return Error.ZixUdp_Uring_SpawnFailed;
            },
        };
    }

    log.logSystem(
        config,
        .INFO,
        "raw listening on {s}:{d} ({d} workers, SO_REUSEPORT + io_uring)",
        .{ config.ip, config.port, workers },
    );

    for (threads) |thread| thread.join();

    if (failed.load(.acquire)) return Error.ZixUdp_Uring_SetupFailed;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const Logger = @import("../../logger/Logger.zig");
const Sink = @import("../Sink.zig");
const socket_poll = @import("../../utils/socket/poll.zig");

/// One test worker running on a thread, with its stop flag and port.
const TestWorker = struct {
    thread: std.Thread,
    port: u16,
    stop: *std.atomic.Value(bool),
};

fn testEcho(datagram: []const u8, _: *const std.Io.net.IpAddress, sink: *Sink) void {
    sink.reply(datagram);
}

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

/// Whether this machine can create an io_uring at all.
fn testRingAvailable() bool {
    var ring = initRing() orelse return false;
    ring.deinit();

    return true;
}

/// Port a raw socket is bound to.
fn testBoundPort(fd: std.posix.socket_t) !u16 {
    var bound: std.posix.sockaddr.in6 = undefined;
    var len: std.posix.socklen_t = address.SOCKADDR_IN6_LEN;
    const rc = linux.getsockname(fd, @ptrCast(&bound), &len);
    if (linux.errno(rc) != .SUCCESS) return error.TestGetsocknameFailed;

    return std.mem.bigToNative(u16, bound.port);
}

/// The one-shot loop alone, on its own ring, as a worker thread body.
fn testOneShotWorker(ctx: WorkerCtx) void {
    defer socket.close(ctx.fd);

    var ring = initRing() orelse return ctx.failSetup();

    var tx = SendBatch.init(ctx.config.allocator, 8, 8 * 64) catch |err| switch (err) {
        error.ZixUdp_SendBatch_OutOfMemory,
        error.ZixUdp_SendBatch_SendFailed,
        => {
            ring.deinit();

            return ctx.failSetup();
        },
    };
    defer tx.deinit();

    _ = runOneShot(testEcho, &ctx, &ring, &tx);
}

/// Start body on a fresh loopback socket.
fn testStart(
    comptime body: fn (WorkerCtx) void,
    logger: *Logger,
    stop: *std.atomic.Value(bool),
    failed: *std.atomic.Value(bool),
) !TestWorker {
    const fd = try socket.open("127.0.0.1", 0, true);
    const port = try testBoundPort(fd);

    const thread = try std.Thread.spawn(.{}, body, .{WorkerCtx{
        .config = testConfig("127.0.0.1", port, logger),
        .fd = fd,
        .worker_id = 0,
        .stop = stop,
        .failed = failed,
    }});

    return .{
        .thread = thread,
        .port = port,
        .stop = stop,
    };
}

fn testServeEcho(ctx: WorkerCtx) void {
    serveWorker(testEcho, ctx);
}

fn testStopWorker(worker: TestWorker) void {
    worker.stop.store(true, .release);
    worker.thread.join();
}

/// Send bytes to 127.0.0.1:port from a fresh socket, return the reply.
fn testRoundtrip(port: u16, bytes: []const u8, out: []u8) ![]u8 {
    const local = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    const client = try local.bind(std.testing.io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
    defer client.close(std.testing.io);

    const dest = try std.Io.net.IpAddress.parse("127.0.0.1", port);
    try client.send(std.testing.io, &dest, bytes);

    if (!try socket_poll.waitReady(client.handle, socket_poll.READABLE, 3000)) {
        return error.TestNoReply;
    }

    const message = try client.receive(std.testing.io, out);

    return message.data;
}

/// Lay out a multishot buffer as the kernel does, return its used length.
fn testMultishotBuf(buf: []u8, namelen: u32, port: u16, payload: []const u8) usize {
    var out = std.mem.zeroes(linux.io_uring_recvmsg_out);
    out.namelen = namelen;
    out.payloadlen = @intCast(payload.len);
    @memcpy(buf[0..RECVMSG_OUT_LEN], std.mem.asBytes(&out));

    var peer = std.mem.zeroes(std.posix.sockaddr.in6);
    peer.port = std.mem.nativeToBig(u16, port);
    @memcpy(buf[RECVMSG_OUT_LEN..][0..NAME_RESERVE], std.mem.asBytes(&peer));

    const payload_off = RECVMSG_OUT_LEN + NAME_RESERVE;
    @memcpy(buf[payload_off..][0..payload.len], payload);

    return payload_off + payload.len;
}

test "zix udp: uring, socketError keeps the condition name" {
    try std.testing.expectEqual(
        Error.ZixUdp_Uring_ParseFailed,
        socketError(error.ZixUdp_Socket_ParseFailed),
    );
    try std.testing.expectEqual(
        Error.ZixUdp_Uring_SocketFailed,
        socketError(error.ZixUdp_Socket_SocketFailed),
    );
    try std.testing.expectEqual(
        Error.ZixUdp_Uring_ReusePortFailed,
        socketError(error.ZixUdp_Socket_ReusePortFailed),
    );
    try std.testing.expectEqual(
        Error.ZixUdp_Uring_BindFailed,
        socketError(error.ZixUdp_Socket_BindFailed),
    );
}

test "zix udp: uring, workerCount keeps an explicit count" {
    try std.testing.expectEqual(@as(usize, 3), workerCount(3));
}

test "zix udp: uring, workerCount of 0 follows the available CPUs" {
    try std.testing.expectEqual(cpu_affinity.availableCpuCount(), workerCount(0));
}

test "zix udp: uring, RECV_SLOTS fits the ring" {
    try std.testing.expect(RECV_SLOTS <= RING_ENTRIES);
}

test "zix udp: uring, RING_BUFS is a power of two" {
    try std.testing.expect(std.math.isPowerOfTwo(RING_BUFS));
}

test "zix udp: uring, parseMultishot recovers the peer and payload" {
    var buf: [256]u8 = @splat(0);
    const used = testMultishotBuf(&buf, NAME_RESERVE, 9100, "ping");

    const datagram = parseMultishot(buf[0..used], 0, 1500) orelse
        return error.TestUnexpectedResult;

    try std.testing.expectEqualStrings("ping", datagram.data);
    try std.testing.expectEqual(std.mem.nativeToBig(u16, 9100), datagram.from.port);
}

test "zix udp: uring, parseMultishot with a cut peer address is null" {
    var buf: [256]u8 = @splat(0);
    const used = testMultishotBuf(&buf, 4, 9100, "ping");

    try std.testing.expect(parseMultishot(buf[0..used], 0, 1500) == null);
}

test "zix udp: uring, parseMultishot of a buffer shorter than the header is null" {
    var buf: [4]u8 = @splat(0);

    try std.testing.expect(parseMultishot(&buf, 0, 1500) == null);
}

test "zix udp: uring, parseMultishot caps the payload at max_payload" {
    var buf: [256]u8 = @splat(0);
    const used = testMultishotBuf(&buf, NAME_RESERVE, 9100, "pingpong");

    const datagram = parseMultishot(buf[0..used], 0, 4) orelse
        return error.TestUnexpectedResult;

    try std.testing.expectEqualStrings("ping", datagram.data);
}

test "zix udp: uring, parseMultishot with a payload past the buffer is null" {
    var buf: [256]u8 = @splat(0);
    const used = testMultishotBuf(&buf, NAME_RESERVE, 9100, "ping");

    try std.testing.expect(parseMultishot(buf[0 .. used - 1], 0, 1500) == null);
}

test "zix udp: uring, parseMultishot skips the control bytes" {
    var buf: [256]u8 = @splat(0);
    _ = testMultishotBuf(&buf, NAME_RESERVE, 9100, "xxping");

    const payload_off = RECVMSG_OUT_LEN + NAME_RESERVE;
    var out = std.mem.zeroes(linux.io_uring_recvmsg_out);
    out.namelen = NAME_RESERVE;
    out.payloadlen = 4;
    @memcpy(buf[0..RECVMSG_OUT_LEN], std.mem.asBytes(&out));

    const datagram = parseMultishot(buf[0 .. payload_off + 6], 2, 1500) orelse
        return error.TestUnexpectedResult;

    try std.testing.expectEqualStrings("ping", datagram.data);
}

test "zix udp: uring, armOneShot delivers a datagram by slot" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var ring = initRing() orelse return error.SkipZigTest;
    defer ring.deinit();

    const fd = try socket.open("127.0.0.1", 0, false);
    defer socket.close(fd);

    var pool = try RecvBatch.init(std.testing.allocator, 8, 64);
    defer pool.deinit();

    armOneShot(&ring, &pool, 5, fd);
    _ = try ring.submit();

    var tx = try SendBatch.init(std.testing.allocator, 1, 64);
    defer tx.deinit();

    _ = tx.queue(try address.parseBind("127.0.0.1", try testBoundPort(fd)), "ping");
    try tx.flush(fd);

    _ = try ring.submit_and_wait(1);
    var cqes: [4]linux.io_uring_cqe = undefined;
    const reaped = try ring.copy_cqes(&cqes, 0);

    try std.testing.expect(reaped >= 1);
    try std.testing.expectEqual(@as(u64, 5), cqes[0].user_data);
    try std.testing.expectEqual(@as(i32, 4), cqes[0].res);
    try std.testing.expectEqualStrings("ping", pool.data[5 * 64 ..][0..4]);
}

test "zix udp: uring, waitOnce with nothing in flight times out" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var ring = initRing() orelse return error.SkipZigTest;
    defer ring.deinit();

    if ((ring.features & linux.IORING_FEAT_EXT_ARG) == 0) return error.SkipZigTest;

    try std.testing.expect(waitOnce(&ring));
}

test "zix udp: uring, run with a non-IP address is ParseFailed" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    // Console off: the expected error line must not reach std.log.err.
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    try std.testing.expectError(
        Error.ZixUdp_Uring_ParseFailed,
        run(testEcho, testConfig("not-an-ip", 9100, &logger)),
    );
}

test "zix udp: uring, run on a non-local address is BindFailed" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig("192.0.2.1", 9100, &logger);
    config.workers = 2;

    try std.testing.expectError(Error.ZixUdp_Uring_BindFailed, run(testEcho, config));
}

test "zix udp: uring, run without memory for the tables is OutOfMemory" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var config = testConfig("127.0.0.1", 9100, &logger);
    config.allocator = std.testing.failing_allocator;

    try std.testing.expectError(Error.ZixUdp_Uring_OutOfMemory, run(testEcho, config));
}

test "zix udp: uring, serveWorker echoes a datagram" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);
    const worker = try testStart(testServeEcho, &logger, &stop, &failed);

    var out: [64]u8 = undefined;
    const reply = testRoundtrip(worker.port, "ping", &out);

    testStopWorker(worker);

    try std.testing.expectEqualStrings("ping", try reply);
    try std.testing.expect(!failed.load(.acquire));
}

test "zix udp: uring, serveWorker serves datagrams one after another" {
    if (comptime !IS_LINUX) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);
    const worker = try testStart(testServeEcho, &logger, &stop, &failed);

    var first_out: [64]u8 = undefined;
    var second_out: [64]u8 = undefined;
    const first = testRoundtrip(worker.port, "one", &first_out);
    const second = testRoundtrip(worker.port, "two", &second_out);

    testStopWorker(worker);

    try std.testing.expectEqualStrings("one", try first);
    try std.testing.expectEqualStrings("two", try second);
}

test "zix udp: uring, serveWorker returns once stop is set" {
    if (comptime !IS_LINUX) return error.SkipZigTest;
    if (!testRingAvailable()) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);
    const worker = try testStart(testServeEcho, &logger, &stop, &failed);

    testStopWorker(worker);

    try std.testing.expect(!failed.load(.acquire));
}

test "zix udp: uring, serveWorker without memory for the send batch fails setup" {
    if (comptime !IS_LINUX) return error.SkipZigTest;
    if (!testRingAvailable()) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);

    var config = testConfig("127.0.0.1", 0, &logger);
    config.allocator = std.testing.failing_allocator;

    serveWorker(testEcho, .{
        .config = config,
        .fd = try socket.open("127.0.0.1", 0, true),
        .worker_id = 0,
        .stop = &stop,
        .failed = &failed,
    });

    try std.testing.expect(failed.load(.acquire));
}

test "zix udp: uring, the one-shot loop echoes a datagram" {
    if (comptime !IS_LINUX) return error.SkipZigTest;
    if (!testRingAvailable()) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();

    var stop = std.atomic.Value(bool).init(false);
    var failed = std.atomic.Value(bool).init(false);
    const worker = try testStart(testOneShotWorker, &logger, &stop, &failed);

    var out: [64]u8 = undefined;
    const reply = testRoundtrip(worker.port, "ping", &out);

    testStopWorker(worker);

    try std.testing.expectEqualStrings("ping", try reply);
    try std.testing.expect(!failed.load(.acquire));
}

