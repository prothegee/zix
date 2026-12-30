//! ZIX fix dispatch UringWorker
//!
//! ### file: src/zix/tcp/fix/dispatch/UringWorker.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One .URING worker of the FIX server: an io_uring ring over one listener,
//! with per-connection receive, one coalesced send per batch, and the
//! heartbeat timer.
//!
//! ### note:
//!
//! The ring belongs to the thread that created it. A connection is
//! half-duplex: its next receive is armed only once its staged replies are
//! sent. A reaped connection is shut down, and its pending receive completes
//! and frees it, so no buffer is freed under a kernel operation.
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
const linux = std.os.linux;
const IoUring = linux.IoUring;
const Config = @import("../Config.zig");
const ServeOpts = @import("../ServeOpts.zig");
const RespSink = @import("../RespSink.zig");
const Session = @import("../Session.zig");
const clock = @import("../clock.zig");
const ring_session = @import("../ring.zig");
const writer = @import("../writer.zig");
const slab = @import("../../../multiplexers/slab.zig");
const AcceptPause = @import("../../../multiplexers/AcceptPause.zig");
const Logger = @import("../../../logger/Logger.zig");
const log = @import("../log.zig");

// --------------------------------------------------------- //
// Fields:

ring: IoUring,
/// fd-indexed connection table, demand-paged.
slots: []?*Conn,
listener_fd: std.posix.fd_t,
allocator: std.mem.Allocator,
/// Our SenderCompID.
comp_id: []const u8,
/// Serving knobs of every session.
opts: ServeOpts,
/// Io handed to a routed handler.
io: std.Io,
/// Per-connection send buffer size, from config.uring_send_buf_size.
send_buf_size: usize,
/// Heartbeat interval in milliseconds, 0 when the timer is off.
hb_ms: u32,
/// The heartbeat interval as a ring timeout. Must outlive the armed SQE.
hb_timespec: linux.kernel_timespec,
/// Generation stamped on each new connection, guards against fd reuse.
gen_counter: u24 = 0,
/// Set when the accept could not be armed. The next loop pass retries it.
accept_pending: bool = false,
/// Limits the log lines of failed accepts, the ring times the pause itself.
accept_pause: AcceptPause = .{},
/// Lifecycle logger, from config.logger. null falls back to std.log.
logger: ?*Logger = null,
/// Set when the heartbeat timeout could not be armed. Retried like accept.
timeout_pending: bool = false,
/// Messages handled by this worker.
messages_served: u64 = 0,

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// SQ entries per worker ring.
const RING_ENTRIES: u16 = 4096;

/// CQ entries per worker ring (multishot completion headroom).
const RING_CQ_ENTRIES: u32 = 16 * 1024;

/// Max CQEs drained per loop pass.
const CQE_BATCH: usize = 512;

/// Wait bound, so the loop sees the stop flag at least this often.
const WAIT_SECONDS: i64 = 1;

/// Per-connection receive buffer. FIX messages are small, so it holds a deep
/// batch of pipelined messages.
const RECV_BUF_SIZE: usize = 64 * 1024;

/// Completion routing tag, carried in the top byte of user_data.
const OpKind = enum(u8) {
    accept,
    recv,
    send,
    close,
    timeout,
    /// The pause after an accept without a free descriptor is over.
    accept_resume,
};

/// Decoded user_data fields.
const Decoded = struct {
    op: OpKind,
    gen: u24,
    fd: linux.fd_t,
};

/// One accepted connection and everything the worker needs to resume it.
const Conn = struct {
    fd: std.posix.fd_t,
    gen: u24 = 0,
    /// Received bytes: whole messages plus at most one partial message.
    buf: []u8,
    filled: usize = 0,
    /// Staged reply bytes, sent from staged_off.
    send_buf: []u8,
    staged: usize = 0,
    staged_off: usize = 0,
    /// Bytes the kernel owns while a send SQE is outstanding.
    inflight: usize = 0,
    closing: bool = false,
    /// FIX session state, kept across receives.
    session: Session = .{},
};

fn packUserData(op: OpKind, gen: u24, fd: linux.fd_t) u64 {
    const fd_bits: u32 = @bitCast(fd);

    return (@as(u64, @intFromEnum(op)) << 56) |
        (@as(u64, gen) << 32) |
        fd_bits;
}

fn unpackUserData(user_data: u64) Decoded {
    return .{
        .op = @enumFromInt(@as(u8, @intCast(user_data >> 56))),
        .gen = @intCast((user_data >> 32) & 0xff_ff_ff),
        .fd = @bitCast(@as(u32, @intCast(user_data & 0xff_ff_ff_ff))),
    };
}

/// The heartbeat interval as a kernel timespec.
fn heartbeatTimespec(hb_ms: u32) linux.kernel_timespec {
    return .{
        .sec = @intCast(hb_ms / 1000),
        .nsec = @intCast((hb_ms % 1000) * std.time.ns_per_ms),
    };
}

/// Best effort: a kernel that rejects TCP_NODELAY still serves the session.
fn setNoDelay(fd: std.posix.fd_t) void {
    std.posix.setsockopt(
        fd,
        std.posix.IPPROTO.TCP,
        std.posix.TCP.NODELAY,
        std.mem.asBytes(&@as(c_int, 1)),
    ) catch |err| switch (err) {
        else => {},
    };
}

/// Create a ring with the single-issuer flags, or a plain ring when the
/// kernel rejects them.
fn initRing() Error!IoUring {
    var params = std.mem.zeroInit(linux.io_uring_params, .{
        .flags = linux.IORING_SETUP_SINGLE_ISSUER |
            linux.IORING_SETUP_DEFER_TASKRUN |
            linux.IORING_SETUP_CQSIZE |
            linux.IORING_SETUP_CLAMP,
        .cq_entries = RING_CQ_ENTRIES,
    });

    return IoUring.init_params(RING_ENTRIES, &params) catch |err| switch (err) {
        else => IoUring.init(RING_ENTRIES, 0) catch |fallback_err| switch (fallback_err) {
            else => return Error.ZixFix_UringWorker_SetupFailed,
        },
    };
}

/// Submit the staged SQEs and wait for at least one completion, bounded by
/// WAIT_SECONDS when the kernel supports it.
fn waitOnce(ring: *IoUring) Error!void {
    if ((ring.features & linux.IORING_FEAT_EXT_ARG) == 0) {
        _ = ring.submit_and_wait(1) catch |err| switch (err) {
            error.SignalInterrupt => return,
            else => return Error.ZixFix_UringWorker_WaitFailed,
        };

        return;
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

    switch (linux.errno(rc)) {
        .SUCCESS, .TIME, .INTR => {},
        else => return Error.ZixFix_UringWorker_WaitFailed,
    }
}

/// Take one SQE. A full queue is submitted once, then the slot is taken again.
fn getSqe(self: *Self) ?*linux.io_uring_sqe {
    return self.ring.get_sqe() catch |err| switch (err) {
        error.SubmissionQueueFull => self.getSqeAfterSubmit(),
    };
}

fn getSqeAfterSubmit(self: *Self) ?*linux.io_uring_sqe {
    _ = self.ring.submit() catch |err| switch (err) {
        else => return null,
    };

    return self.ring.get_sqe() catch |err| switch (err) {
        error.SubmissionQueueFull => null,
    };
}

fn lookup(self: *Self, decoded: Decoded) ?*Conn {
    if (decoded.fd < 0) return null;

    const idx: usize = @intCast(decoded.fd);
    if (idx >= self.slots.len) return null;

    const conn = self.slots[idx] orelse return null;
    if (conn.gen != decoded.gen) return null;

    return conn;
}

fn allocConn(self: *Self, fd: std.posix.fd_t) ?*Conn {
    const conn = self.allocator.create(Conn) catch |err| switch (err) {
        error.OutOfMemory => return null,
    };
    const buf = self.allocator.alloc(u8, RECV_BUF_SIZE) catch |err| switch (err) {
        error.OutOfMemory => {
            self.allocator.destroy(conn);

            return null;
        },
    };
    const send_buf = self.allocator.alloc(u8, self.send_buf_size) catch |err| switch (err) {
        error.OutOfMemory => {
            self.allocator.free(buf);
            self.allocator.destroy(conn);

            return null;
        },
    };

    conn.* = .{
        .fd = fd,
        .buf = buf,
        .send_buf = send_buf,
    };

    return conn;
}

fn freeConn(self: *Self, conn: *Conn) void {
    self.allocator.free(conn.send_buf);
    self.allocator.free(conn.buf);
    self.allocator.destroy(conn);
}

fn armAccept(self: *Self) void {
    const sqe = self.getSqe() orelse {
        self.accept_pending = true;

        return;
    };

    sqe.prep_multishot_accept(self.listener_fd, null, null, 0);
    sqe.user_data = packUserData(.accept, 0, self.listener_fd);
}

fn armTimeout(self: *Self) void {
    if (self.hb_ms == 0) return;

    const sqe = self.getSqe() orelse {
        self.timeout_pending = true;

        return;
    };

    sqe.prep_timeout(&self.hb_timespec, 0, 0);
    sqe.user_data = packUserData(.timeout, 0, self.listener_fd);
}

/// Accept again after a failed accept. Out of descriptors or memory the ring waits
/// first, because an accept armed now fails at once and spins the loop.
fn retryAccept(self: *Self, errno: linux.E) void {
    if (!AcceptPause.outOfResources(errno)) return self.armAccept();

    if (self.accept_pause.begin(AcceptPause.nowMs())) {
        log.logWith(self.logger, .WARN, "accept error: {s}", .{@tagName(errno)});
    }

    const sqe = self.getSqe() orelse return self.armAccept();
    sqe.prep_timeout(&AcceptPause.PAUSE_TIMESPEC, 0, 0);
    sqe.user_data = packUserData(.accept_resume, 0, self.listener_fd);
}

fn armRecv(self: *Self, conn: *Conn) void {
    if (conn.filled >= conn.buf.len) {
        self.beginClose(conn);

        return;
    }

    const sqe = self.getSqe() orelse {
        self.beginClose(conn);

        return;
    };

    sqe.prep_recv(conn.fd, conn.buf[conn.filled..], 0);
    sqe.user_data = packUserData(.recv, conn.gen, conn.fd);
}

fn submitSend(self: *Self, conn: *Conn) void {
    const sqe = self.getSqe() orelse {
        self.finishClose(conn);

        return;
    };

    const payload = conn.send_buf[conn.staged_off..][0..conn.staged];
    sqe.prep_send(conn.fd, payload, linux.MSG.NOSIGNAL);
    sqe.user_data = packUserData(.send, conn.gen, conn.fd);
    conn.inflight = payload.len;
}

fn beginClose(self: *Self, conn: *Conn) void {
    conn.closing = true;
    if (conn.inflight > 0) return;

    if (conn.staged > 0) {
        self.submitSend(conn);

        return;
    }

    self.finishClose(conn);
}

/// Clear the slot, free the connection, then hand the close to the ring. A
/// full submission queue falls back to a direct close, the fd never leaks.
fn finishClose(self: *Self, conn: *Conn) void {
    const fd = conn.fd;
    const idx: usize = @intCast(fd);
    if (idx < self.slots.len and self.slots[idx] == conn) self.slots[idx] = null;

    self.freeConn(conn);

    const sqe = self.getSqe() orelse {
        _ = linux.close(fd);

        return;
    };

    sqe.prep_close(fd);
    sqe.user_data = packUserData(.close, 0, fd);
}

/// Shut a silent session down. Its pending receive then completes with 0 and
/// frees it through beginClose.
fn reap(conn: *Conn) void {
    conn.closing = true;
    _ = linux.shutdown(conn.fd, linux.SHUT.RDWR);
}

fn handleAccept(self: *Self, cqe: linux.io_uring_cqe) void {
    const rearm = (cqe.flags & linux.IORING_CQE_F_MORE) == 0;
    if (cqe.res < 0) {
        if (rearm) self.retryAccept(cqe.err());

        return;
    }
    defer if (rearm) self.armAccept();

    const conn_fd: std.posix.fd_t = cqe.res;
    const idx: usize = @intCast(conn_fd);
    if (idx >= self.slots.len) {
        _ = linux.close(conn_fd);

        return;
    }

    setNoDelay(conn_fd);

    const conn = self.allocConn(conn_fd) orelse {
        _ = linux.close(conn_fd);

        return;
    };

    self.gen_counter +%= 1;
    conn.gen = self.gen_counter;
    self.slots[idx] = conn;

    self.armRecv(conn);
}

fn handleRecv(self: *Self, cqe: linux.io_uring_cqe, decoded: Decoded) void {
    const conn = self.lookup(decoded) orelse return;

    if (cqe.res <= 0 or conn.closing) {
        self.beginClose(conn);

        return;
    }

    conn.filled += @intCast(cqe.res);
    conn.session.last_activity_ms = clock.monotonicMs();
    conn.session.sent_test_request = false;

    const close = self.dispatch(conn);
    self.afterDispatch(conn, close);
}

fn handleSend(self: *Self, cqe: linux.io_uring_cqe, decoded: Decoded) void {
    const conn = self.lookup(decoded) orelse return;

    if (cqe.res < 0) {
        conn.inflight = 0;
        conn.staged = 0;
        conn.staged_off = 0;
        self.beginClose(conn);

        return;
    }

    const sent: usize = @intCast(cqe.res);
    if (sent < conn.inflight) {
        conn.staged_off += sent;
        conn.staged -= sent;
        conn.inflight = 0;
        self.submitSend(conn);

        return;
    }

    conn.staged = 0;
    conn.staged_off = 0;
    conn.inflight = 0;

    if (conn.closing) {
        self.finishClose(conn);

        return;
    }

    self.armRecv(conn);
}

/// Heartbeat tick: TestRequest to every idle logged-on session, reap one that
/// stayed silent through the Logout, then re-arm the timer.
fn handleTimeout(self: *Self) void {
    const now = clock.monotonicMs();

    for (self.slots) |slot| {
        const conn = slot orelse continue;
        if (conn.closing) continue;

        if (ring_session.heartbeatTick(&conn.session, self.comp_id, conn.fd, now, self.hb_ms)) {
            reap(conn);
        }
    }

    self.armTimeout();
}

/// Send the staged replies, or close, or wait for more bytes.
fn afterDispatch(self: *Self, conn: *Conn, close: bool) void {
    if (conn.staged > 0) {
        if (close) conn.closing = true;

        self.submitSend(conn);

        return;
    }

    if (close) {
        self.beginClose(conn);

        return;
    }

    self.armRecv(conn);
}

/// Answer every whole message in conn.buf, stage the replies in send_buf,
/// then move the trailing partial message to the front.
///
/// Note:
/// - Runs only with no send in flight, so the sink stages from the front of
///   send_buf.
///
/// Return:
/// - true when the session must close
fn dispatch(self: *Self, conn: *Conn) bool {
    var sink: RespSink = .{
        .fd = conn.fd,
        .buf = conn.send_buf,
    };
    writer.tl_resp_sink = &sink;
    defer writer.tl_resp_sink = null;

    const result = ring_session.processRing(
        &conn.session,
        self.comp_id,
        self.opts,
        conn.buf[0..conn.filled],
        conn.fd,
        self.io,
    );
    self.messages_served += result.served;

    if (result.consumed >= conn.filled) {
        conn.filled = 0;
    } else if (result.consumed > 0) {
        const rest = conn.filled - result.consumed;
        std.mem.copyForwards(u8, conn.buf[0..rest], conn.buf[result.consumed..conn.filled]);
        conn.filled = rest;
    }

    conn.staged = sink.len;
    conn.staged_off = 0;

    return result.close or sink.failed;
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// No memory for the connection slot table
    /// E.Q.: error.ZixUtils_Slab_OutOfMemory
    ZixFix_UringWorker_OutOfMemory,
    /// The connection slot table could not be mapped
    /// E.Q.: error.ZixUtils_Slab_MapFailed
    ZixFix_UringWorker_MapFailed,
    /// The ring could not be created
    ZixFix_UringWorker_SetupFailed,
    /// Waiting on the ring failed
    ZixFix_UringWorker_WaitFailed,
};

/// Create a worker over an already bound listener.
///
/// Param:
/// allocator - std.mem.Allocator (connection buffers)
/// config - Config (comp_id, io, buffer sizes, and the slot table size)
/// listener_fd - std.posix.fd_t (bound listener, owned by the caller)
/// opts - ServeOpts (serving knobs of every session)
///
/// Return:
/// - Self
/// - Error.ZixFix_UringWorker_OutOfMemory or MapFailed when the slot table fails
/// - Error.ZixFix_UringWorker_SetupFailed when the ring cannot be created
pub fn init(
    allocator: std.mem.Allocator,
    config: Config,
    listener_fd: std.posix.fd_t,
    opts: ServeOpts,
) Error!Self {
    const slots = slab.mapZeroedSlots(
        ?*Conn,
        config.uring_max_conns_per_worker,
    ) catch |err| switch (err) {
        error.ZixUtils_Slab_OutOfMemory => return Error.ZixFix_UringWorker_OutOfMemory,
        error.ZixUtils_Slab_MapFailed => return Error.ZixFix_UringWorker_MapFailed,
    };
    errdefer slab.unmapSlots(slots);

    const ring = try initRing();

    return .{
        .ring = ring,
        .slots = slots,
        .listener_fd = listener_fd,
        .allocator = allocator,
        .comp_id = config.comp_id,
        .opts = opts,
        .io = config.io,
        .send_buf_size = config.uring_send_buf_size,
        .logger = config.logger,
        .hb_ms = opts.heartbeat_timeout_ms,
        .hb_timespec = heartbeatTimespec(opts.heartbeat_timeout_ms),
    };
}

/// Close and free every open connection, then release the ring and slots.
///
/// Note:
/// - The ring goes first, so no kernel operation still owns a buffer that is
///   freed after it.
pub fn deinit(self: *Self) void {
    self.ring.deinit();

    for (self.slots) |slot| {
        if (slot) |conn| {
            _ = linux.close(conn.fd);
            self.freeConn(conn);
        }
    }

    slab.unmapSlots(self.slots);
}

/// Accept and serve sessions until stop is set.
///
/// Param:
/// stop - *std.atomic.Value(bool) (shared stop flag of the worker group)
///
/// Return:
/// - void once stop is set
/// - Error.ZixFix_UringWorker_WaitFailed when waiting on the ring fails
pub fn service(self: *Self, stop: *std.atomic.Value(bool)) Error!void {
    self.armAccept();
    self.armTimeout();

    var cqes: [CQE_BATCH]linux.io_uring_cqe = undefined;
    while (!stop.load(.acquire)) {
        try waitOnce(&self.ring);

        if (self.accept_pending) {
            self.accept_pending = false;
            self.armAccept();
        }

        if (self.timeout_pending) {
            self.timeout_pending = false;
            self.armTimeout();
        }

        const count = self.ring.copy_cqes(&cqes, 0) catch |err| switch (err) {
            else => return Error.ZixFix_UringWorker_WaitFailed,
        };

        for (cqes[0..count]) |cqe| {
            const decoded = unpackUserData(cqe.user_data);
            switch (decoded.op) {
                .accept => self.handleAccept(cqe),
                .recv => self.handleRecv(cqe, decoded),
                .send => self.handleSend(cqe, decoded),
                .timeout => self.handleTimeout(),
                .close => {},
                .accept_resume => self.armAccept(),
            }
        }
    }
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const builtin = @import("builtin");

/// The ring code only compiles for Linux.
const linux_only = builtin.target.os.tag == .linux;

const wire = @import("../wire.zig");
const builder = @import("../builder.zig");
const msg_type = @import("../msg_type.zig");

fn testConfig() Config {
    return .{
        .io = std.testing.io,
        .ip = "127.0.0.1",
        .port = 0,
        .comp_id = "ZIX",
        .dispatch_model = .URING,
        .uring_max_conns_per_worker = 1024,
    };
}

/// A worker with no ring, for the dispatch tests.
fn testWorker() Self {
    return .{
        .ring = undefined,
        .slots = &.{},
        .listener_fd = -1,
        .allocator = std.testing.allocator,
        .comp_id = "ZIX",
        .opts = .{},
        .io = std.testing.io,
        .send_buf_size = 4096,
        .hb_ms = 0,
        .hb_timespec = heartbeatTimespec(0),
    };
}

/// A connection over caller buffers, holding bytes as received.
fn testConn(buf: []u8, send_buf: []u8, bytes: []const u8) Conn {
    @memcpy(buf[0..bytes.len], bytes);

    return .{
        .fd = -1,
        .buf = buf,
        .filled = bytes.len,
        .send_buf = send_buf,
    };
}

/// Append one client message to buf at len, return the new length.
fn testAppend(buf: []u8, len: usize, seq: u32, msgtype: []const u8) !usize {
    return len + try builder.buildMessage(buf[len..], "CLIENT", "ZIX", seq, msgtype, &.{});
}

/// Whether this host can create a ring at all.
fn testRingAvailable() bool {
    var ring = initRing() catch |err| switch (err) {
        else => return false,
    };
    ring.deinit();

    return true;
}

/// Create a worker and serve until stop, all on the calling thread. A ring
/// must be used by the thread that created it.
fn testServe(
    listener_fd: std.posix.fd_t,
    opts: ServeOpts,
    stop: *std.atomic.Value(bool),
) Error!void {
    var worker = try Self.init(std.testing.allocator, testConfig(), listener_fd, opts);
    defer worker.deinit();

    try worker.service(stop);
}

/// Write bytes to client and flush.
fn testSend(client: std.Io.net.Stream, bytes: []const u8) !void {
    var write_buf: [64]u8 = undefined;
    var stream_writer = client.writer(std.testing.io, &write_buf);
    try stream_writer.interface.writeAll(bytes);
    try stream_writer.interface.flush();
}

/// Read until the peer closes, return every byte.
fn testReadToEnd(client: std.Io.net.Stream, out: []u8) ![]const u8 {
    var stream_reader = client.reader(std.testing.io, out);
    const reader = &stream_reader.interface;
    while (true) {
        reader.fillMore() catch |err| switch (err) {
            error.EndOfStream => break,
            else => return err,
        };
    }

    return reader.buffered();
}

/// Opcode of the only entry waiting in the submission queue.
fn testStagedOp(ring: *IoUring) !linux.IORING_OP {
    try std.testing.expectEqual(@as(u32, 1), ring.sq_ready());

    return ring.sq.sqes[ring.sq.sqe_head & ring.sq.mask].opcode;
}

/// Completion of a multishot accept that ended with errno.
fn testFailedAccept(errno: linux.E) linux.io_uring_cqe {
    return .{
        .user_data = 0,
        .res = -@as(i32, @intFromEnum(errno)),
        .flags = 0,
    };
}

test "zix fix: UringWorker, user_data round trip keeps every field" {
    if (comptime !linux_only) return error.SkipZigTest;

    const decoded = unpackUserData(packUserData(.timeout, 0xab_cd_ef, 1234));

    try std.testing.expectEqual(OpKind.timeout, decoded.op);
    try std.testing.expectEqual(@as(u24, 0xab_cd_ef), decoded.gen);
    try std.testing.expectEqual(@as(linux.fd_t, 1234), decoded.fd);
}

test "zix fix: UringWorker, user_data round trip keeps a negative fd" {
    if (comptime !linux_only) return error.SkipZigTest;

    const decoded = unpackUserData(packUserData(.close, 0, -1));

    try std.testing.expectEqual(OpKind.close, decoded.op);
    try std.testing.expectEqual(@as(linux.fd_t, -1), decoded.fd);
}

test "zix fix: UringWorker, heartbeatTimespec splits seconds and nanoseconds" {
    if (comptime !linux_only) return error.SkipZigTest;

    const spec = heartbeatTimespec(2500);

    try std.testing.expectEqual(@as(i64, 2), spec.sec);
    try std.testing.expectEqual(@as(i64, 500 * std.time.ns_per_ms), spec.nsec);
}

test "zix fix: UringWorker, dispatch stages the replies of a batch" {
    if (comptime !linux_only) return error.SkipZigTest;

    var worker = testWorker();
    var recv: [4096]u8 = undefined;
    var send: [4096]u8 = undefined;
    var msg: [1024]u8 = undefined;
    var len = try testAppend(&msg, 0, 1, msg_type.Logon);
    len = try testAppend(&msg, len, 2, msg_type.Heartbeat);
    var conn = testConn(&recv, &send, msg[0..len]);

    const close = worker.dispatch(&conn);

    try std.testing.expect(!close);
    try std.testing.expectEqual(@as(usize, 0), conn.filled);
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, send[0..conn.staged], "8=FIX"));
    try std.testing.expectEqual(@as(u64, 2), worker.messages_served);
}

test "zix fix: UringWorker, dispatch keeps a partial message at the front" {
    if (comptime !linux_only) return error.SkipZigTest;

    var worker = testWorker();
    var recv: [4096]u8 = undefined;
    var send: [4096]u8 = undefined;
    var msg: [1024]u8 = undefined;
    const first = try testAppend(&msg, 0, 1, msg_type.Logon);
    const len = try testAppend(&msg, first, 2, msg_type.Heartbeat);
    var conn = testConn(&recv, &send, msg[0 .. len - 4]);

    _ = worker.dispatch(&conn);

    try std.testing.expectEqual(len - 4 - first, conn.filled);
    try std.testing.expectEqualStrings(msg[first .. len - 4], recv[0..conn.filled]);
}

test "zix fix: UringWorker, dispatch closes after a Logout" {
    if (comptime !linux_only) return error.SkipZigTest;

    var worker = testWorker();
    var recv: [4096]u8 = undefined;
    var send: [4096]u8 = undefined;
    var msg: [1024]u8 = undefined;
    const len = try testAppend(&msg, 0, 1, msg_type.Logout);
    var conn = testConn(&recv, &send, msg[0..len]);

    try std.testing.expect(worker.dispatch(&conn));
    try std.testing.expect(conn.staged > 0);
}

test "zix fix: UringWorker, dispatch clears the sink after the batch" {
    if (comptime !linux_only) return error.SkipZigTest;

    var worker = testWorker();
    var recv: [4096]u8 = undefined;
    var send: [4096]u8 = undefined;
    var msg: [1024]u8 = undefined;
    const len = try testAppend(&msg, 0, 1, msg_type.Heartbeat);
    var conn = testConn(&recv, &send, msg[0..len]);

    _ = worker.dispatch(&conn);

    try std.testing.expect(writer.tl_resp_sink == null);
}

test "zix fix: UringWorker, init and deinit release the ring and slots" {
    if (comptime !linux_only) return error.SkipZigTest;

    var worker = Self.init(
        std.testing.allocator,
        testConfig(),
        -1,
        .{ .heartbeat_timeout_ms = 1500 },
    ) catch |err| switch (err) {
        // A sandbox without io_uring cannot run this test.
        error.ZixFix_UringWorker_SetupFailed => return error.SkipZigTest,
        else => return err,
    };
    defer worker.deinit();

    try std.testing.expectEqual(@as(usize, 1024), worker.slots.len);
    try std.testing.expectEqual(@as(usize, 64 * 1024), worker.send_buf_size);
    try std.testing.expectEqual(@as(u32, 1500), worker.hb_ms);
    try std.testing.expectEqualStrings("ZIX", worker.comp_id);
}

test "zix fix: UringWorker, service serves a session over a loopback listener" {
    if (comptime !linux_only) return error.SkipZigTest;

    // A sandbox without io_uring cannot run this test.
    if (!testRingAvailable()) return error.SkipZigTest;

    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var listener = try address.listen(std.testing.io, .{});
    defer listener.deinit(std.testing.io);

    var stop = std.atomic.Value(bool).init(false);
    var future = try std.testing.io.concurrent(testServe, .{
        listener.socket.handle,
        ServeOpts{},
        &stop,
    });

    const client = try listener.socket.address.connect(std.testing.io, .{
        .mode = .stream,
    });

    var msg: [1024]u8 = undefined;
    var len = try testAppend(&msg, 0, 1, msg_type.Logon);
    len = try testAppend(&msg, len, 2, msg_type.Logout);
    const sent = testSend(client, msg[0..len]);

    var out: [wire.MAX_MSG_SIZE]u8 = undefined;
    const got = testReadToEnd(client, &out);

    client.close(std.testing.io);
    stop.store(true, .release);
    const served = future.await(std.testing.io);

    try sent;
    try served;
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, try got, "8=FIX.4.2"));
}

test "zix fix: UringWorker, heartbeat timer sends TestRequest then Logout" {
    if (comptime !linux_only) return error.SkipZigTest;

    // A sandbox without io_uring cannot run this test.
    if (!testRingAvailable()) return error.SkipZigTest;

    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var listener = try address.listen(std.testing.io, .{});
    defer listener.deinit(std.testing.io);

    var stop = std.atomic.Value(bool).init(false);
    var future = try std.testing.io.concurrent(testServe, .{
        listener.socket.handle,
        ServeOpts{ .heartbeat_timeout_ms = 40 },
        &stop,
    });

    const client = try listener.socket.address.connect(std.testing.io, .{
        .mode = .stream,
    });

    var msg: [1024]u8 = undefined;
    const len = try testAppend(&msg, 0, 1, msg_type.Logon);
    const sent = testSend(client, msg[0..len]);

    var out: [wire.MAX_MSG_SIZE]u8 = undefined;
    const got = testReadToEnd(client, &out);

    client.close(std.testing.io);
    stop.store(true, .release);
    const served = future.await(std.testing.io);

    try sent;
    try served;
    const bytes = try got;
    try std.testing.expect(std.mem.indexOf(u8, bytes, "35=A\x01") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "35=1\x01") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "35=5\x01") != null);
}

test "zix fix: UringWorker, handleAccept waits before the next accept when out of descriptors" {
    if (!testRingAvailable()) return error.SkipZigTest;

    var worker = try Self.init(std.testing.allocator, testConfig(), -1, .{});
    defer worker.deinit();

    worker.accept_pause.log_after_ms = std.math.maxInt(u64);
    worker.handleAccept(testFailedAccept(.MFILE));

    try std.testing.expectEqual(linux.IORING_OP.TIMEOUT, try testStagedOp(&worker.ring));
}

test "zix fix: UringWorker, handleAccept accepts again at once after a lost client" {
    if (!testRingAvailable()) return error.SkipZigTest;

    var worker = try Self.init(std.testing.allocator, testConfig(), -1, .{});
    defer worker.deinit();

    worker.handleAccept(testFailedAccept(.CONNABORTED));

    try std.testing.expectEqual(linux.IORING_OP.ACCEPT, try testStagedOp(&worker.ring));
}

