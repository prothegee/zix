//! ZIX Tcp dispatch UringWorker
//!
//! ### file: src/zix/tcp/dispatch/UringWorker.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One io_uring worker of the framed .URING model: its ring, its fd slot
//! table, and the connections it accepted.
//!
//! ### note:
//!
//! One connection is half-duplex: while a send is in flight no recv is armed,
//! so send_buf never moves under the kernel. The FrameFn replies stage into a
//! RespSink over send_buf and leave as one ring send per readable batch.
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
const RespSink = @import("../RespSink.zig");
const frame = @import("../frame.zig");
const FrameFn = frame.FrameFn;
const slab = @import("../../multiplexers/slab.zig");
const AcceptPause = @import("../../multiplexers/AcceptPause.zig");
const Logger = @import("../../logger/Logger.zig");
const log = @import("../log.zig");

// --------------------------------------------------------- //
// Fields:

ring: IoUring,
/// fd-indexed connection table, demand-paged.
slots: []?*Conn,
listener_fd: std.posix.fd_t,
allocator: std.mem.Allocator,
frame_fn: FrameFn,
/// Per-connection receive buffer size, from config.max_recv_buf.
recv_buf_size: usize,
/// Per-connection send buffer size, from config.uring_send_buf_size.
send_buf_size: usize,
/// Generation stamped on each new connection, guards against fd reuse.
gen_counter: u24 = 0,
/// Set when the accept could not be armed. The next loop pass retries it.
accept_pending: bool = false,
/// Limits the log lines of failed accepts, the ring times the pause itself.
accept_pause: AcceptPause = .{},
/// Lifecycle logger, from config.logger. null falls back to std.log.
logger: ?*Logger = null,
/// Frames handed to frame_fn by this worker.
frames_served: u64 = 0,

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

const FrameOutcome = enum {
    keep_alive,
    close,
};

/// Completion routing tag, carried in the top byte of user_data.
const OpKind = enum(u8) {
    accept,
    recv,
    send,
    close,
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
    /// Received bytes, whole frames plus at most one partial frame.
    buf: []u8,
    filled: usize = 0,
    /// Staged reply bytes, sent from staged_off.
    send_buf: []u8,
    staged: usize = 0,
    staged_off: usize = 0,
    /// Bytes the kernel owns while a send SQE is outstanding.
    inflight: usize = 0,
    closing: bool = false,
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

/// Whether a frame of payload length len can be served from a buf_len buffer.
fn frameFits(len: u32, buf_len: usize) bool {
    if (len == 0) return false;

    if (len > frame.FRAME_MAX_PAYLOAD) return false;

    return frame.FRAME_LEN_PREFIX + len <= buf_len;
}

/// Best effort: a kernel that rejects TCP_NODELAY still serves the frames.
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
            else => return Error.ZixTcp_UringWorker_SetupFailed,
        },
    };
}

/// Submit the staged SQEs and wait for at least one completion, bounded by
/// WAIT_SECONDS when the kernel supports it.
fn waitOnce(ring: *IoUring) Error!void {
    if ((ring.features & linux.IORING_FEAT_EXT_ARG) == 0) {
        _ = ring.submit_and_wait(1) catch |err| switch (err) {
            error.SignalInterrupt => return,
            else => return Error.ZixTcp_UringWorker_WaitFailed,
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
        else => return Error.ZixTcp_UringWorker_WaitFailed,
    }
}

fn getSqe(self: *Self) ?*linux.io_uring_sqe {
    if (self.ring.get_sqe()) |sqe| return sqe else |_| {}

    _ = self.ring.submit() catch |err| switch (err) {
        else => return null,
    };

    return self.ring.get_sqe() catch |err| switch (err) {
        else => null,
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
    const buf = self.allocator.alloc(u8, self.recv_buf_size) catch |err| switch (err) {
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

    if (cqe.res <= 0) {
        self.beginClose(conn);

        return;
    }

    conn.filled += @intCast(cqe.res);

    const outcome = self.dispatch(conn);
    self.afterDispatch(conn, outcome);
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

/// Send the staged replies, or close, or wait for more bytes.
fn afterDispatch(self: *Self, conn: *Conn, outcome: FrameOutcome) void {
    if (conn.staged > 0) {
        if (outcome == .close) conn.closing = true;

        self.submitSend(conn);

        return;
    }

    if (outcome == .close) {
        self.beginClose(conn);

        return;
    }

    self.armRecv(conn);
}

/// Call frame_fn for every whole frame in conn.buf, stage the replies in
/// send_buf, then move the trailing partial frame to the front.
///
/// Note:
/// - Runs only with no send in flight, so the sink stages from the front of
///   send_buf.
fn dispatch(self: *Self, conn: *Conn) FrameOutcome {
    var sink: RespSink = .{
        .fd = conn.fd,
        .buf = conn.send_buf,
    };
    frame.tl_resp_sink = &sink;
    defer frame.tl_resp_sink = null;

    var consumed: usize = 0;
    var keep_alive = true;
    while (conn.filled - consumed >= frame.FRAME_LEN_PREFIX) {
        const pending = conn.buf[consumed..conn.filled];
        const len = std.mem.readInt(u32, pending[0..frame.FRAME_LEN_PREFIX], .big);
        if (!frameFits(len, conn.buf.len)) {
            keep_alive = false;

            break;
        }

        const need = frame.FRAME_LEN_PREFIX + len;
        if (pending.len < need) break;

        self.frame_fn(pending[frame.FRAME_LEN_PREFIX..need], conn.fd);
        consumed += need;
        self.frames_served += 1;
    }

    if (consumed >= conn.filled) {
        conn.filled = 0;
    } else if (consumed > 0) {
        const rest = conn.filled - consumed;
        std.mem.copyForwards(u8, conn.buf[0..rest], conn.buf[consumed..conn.filled]);
        conn.filled = rest;
    }

    conn.staged = sink.len;
    conn.staged_off = 0;

    if (sink.failed) return .close;

    if (!keep_alive) return .close;

    return .keep_alive;
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// No memory for the connection slot table
    ZixTcp_UringWorker_OutOfMemory,
    /// The connection slot table could not be mapped
    ZixTcp_UringWorker_MapFailed,
    /// The ring could not be created
    ZixTcp_UringWorker_SetupFailed,
    /// Waiting on the ring failed
    ZixTcp_UringWorker_WaitFailed,
};

/// Create a worker over an already bound listener.
///
/// Param:
/// allocator - std.mem.Allocator (connection buffers)
/// config - Config (buffer sizes and the slot table size)
/// listener_fd - std.posix.fd_t (bound listener, owned by the caller)
/// frame_fn - FrameFn (per-frame callback)
///
/// Return:
/// - Self
/// - Error.ZixTcp_UringWorker_OutOfMemory or MapFailed when the slot table fails
/// - Error.ZixTcp_UringWorker_SetupFailed when the ring cannot be created
pub fn init(
    allocator: std.mem.Allocator,
    config: Config,
    listener_fd: std.posix.fd_t,
    frame_fn: FrameFn,
) Error!Self {
    const slots = slab.mapZeroedSlots(
        ?*Conn,
        config.uring_max_conns_per_worker,
    ) catch |err| switch (err) {
        error.ZixUtils_Slab_OutOfMemory => return Error.ZixTcp_UringWorker_OutOfMemory,
        error.ZixUtils_Slab_MapFailed => return Error.ZixTcp_UringWorker_MapFailed,
    };
    errdefer slab.unmapSlots(slots);

    const ring = try initRing();

    return .{
        .ring = ring,
        .slots = slots,
        .listener_fd = listener_fd,
        .allocator = allocator,
        .frame_fn = frame_fn,
        .recv_buf_size = config.max_recv_buf,
        .send_buf_size = config.uring_send_buf_size,
        .logger = config.logger,
    };
}

/// Close and free every open connection, then release the slots and the ring.
pub fn deinit(self: *Self) void {
    for (self.slots) |slot| {
        if (slot) |conn| {
            _ = linux.close(conn.fd);
            self.freeConn(conn);
        }
    }

    slab.unmapSlots(self.slots);
    self.ring.deinit();
}

/// Accept and serve connections until stop is set.
///
/// Param:
/// stop - *std.atomic.Value(bool) (shared stop flag of the worker group)
///
/// Return:
/// - void once stop is set
/// - Error.ZixTcp_UringWorker_WaitFailed when waiting on the ring fails
pub fn service(self: *Self, stop: *std.atomic.Value(bool)) Error!void {
    self.armAccept();

    var cqes: [CQE_BATCH]linux.io_uring_cqe = undefined;
    while (!stop.load(.acquire)) {
        try waitOnce(&self.ring);

        if (self.accept_pending) {
            self.accept_pending = false;
            self.armAccept();
        }

        const count = self.ring.copy_cqes(&cqes, 0) catch |err| switch (err) {
            else => return Error.ZixTcp_UringWorker_WaitFailed,
        };

        for (cqes[0..count]) |cqe| {
            const decoded = unpackUserData(cqe.user_data);
            switch (decoded.op) {
                .accept => self.handleAccept(cqe),
                .recv => self.handleRecv(cqe, decoded),
                .send => self.handleSend(cqe, decoded),
                .close => {},
                .accept_resume => self.armAccept(),
            }
        }
    }
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

/// Frames seen by testCountFrame, shared across the test worker.
var test_frames_seen = std.atomic.Value(u32).init(0);

fn testCountFrame(_: []const u8, _: std.posix.fd_t) void {
    _ = test_frames_seen.fetchAdd(1, .acq_rel);
}

/// Reply to every frame with the same payload.
fn testEchoFrame(payload: []const u8, fd: std.posix.fd_t) void {
    frame.frameRespond(fd, payload) catch |err| switch (err) {
        // The test reads the staged bytes, a failure shows up there.
        else => {},
    };
}

/// A worker with no ring, for the dispatch tests.
fn testWorker(frame_fn: FrameFn) Self {
    return .{
        .ring = undefined,
        .slots = &.{},
        .listener_fd = -1,
        .allocator = std.testing.allocator,
        .frame_fn = frame_fn,
        .recv_buf_size = 64,
        .send_buf_size = 64,
    };
}

fn testConn(buf: []u8, send_buf: []u8, bytes: []const u8) Conn {
    @memcpy(buf[0..bytes.len], bytes);

    return .{
        .fd = -1,
        .buf = buf,
        .filled = bytes.len,
        .send_buf = send_buf,
    };
}

fn testConfig() Config {
    return .{
        .io = std.testing.io,
        .ip = "127.0.0.1",
        .port = 0,
        .dispatch_model = .URING,
        .uring_max_conns_per_worker = 1024,
    };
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
fn testServe(listener_fd: std.posix.fd_t, stop: *std.atomic.Value(bool)) Error!void {
    var worker = try Self.init(std.testing.allocator, testConfig(), listener_fd, testEchoFrame);
    defer worker.deinit();

    try worker.service(stop);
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

test "zix tcp: UringWorker, user_data round trip keeps every field" {
    const decoded = unpackUserData(packUserData(.send, 0xab_cd_ef, 1234));

    try std.testing.expectEqual(OpKind.send, decoded.op);
    try std.testing.expectEqual(@as(u24, 0xab_cd_ef), decoded.gen);
    try std.testing.expectEqual(@as(linux.fd_t, 1234), decoded.fd);
}

test "zix tcp: UringWorker, user_data round trip keeps a negative fd" {
    const decoded = unpackUserData(packUserData(.close, 0, -1));

    try std.testing.expectEqual(OpKind.close, decoded.op);
    try std.testing.expectEqual(@as(linux.fd_t, -1), decoded.fd);
}

test "zix tcp: UringWorker, user_data round trip keeps the u24 max gen" {
    const decoded = unpackUserData(packUserData(.recv, std.math.maxInt(u24), 7));

    try std.testing.expectEqual(@as(u24, std.math.maxInt(u24)), decoded.gen);
}

test "zix tcp: UringWorker, frameFits accepts a frame that fills buf" {
    try std.testing.expect(frameFits(60, 64));
}

test "zix tcp: UringWorker, frameFits rejects a zero length" {
    try std.testing.expect(!frameFits(0, 64));
}

test "zix tcp: UringWorker, frameFits rejects a frame past buf" {
    try std.testing.expect(!frameFits(61, 64));
}

test "zix tcp: UringWorker, frameFits rejects a frame past FRAME_MAX_PAYLOAD" {
    const too_large: u32 = @intCast(frame.FRAME_MAX_PAYLOAD + 1);

    try std.testing.expect(!frameFits(too_large, std.math.maxInt(usize)));
}

test "zix tcp: UringWorker, dispatch parses a whole frame" {
    var worker = testWorker(testEchoFrame);
    var buf: [64]u8 = undefined;
    var send_buf: [64]u8 = undefined;
    var conn = testConn(&buf, &send_buf, &.{ 0, 0, 0, 2, 'h', 'i' });

    const outcome = worker.dispatch(&conn);

    try std.testing.expectEqual(FrameOutcome.keep_alive, outcome);
    try std.testing.expectEqual(@as(usize, 0), conn.filled);
    try std.testing.expectEqualSlices(
        u8,
        &.{ 0, 0, 0, 2, 'h', 'i' },
        conn.send_buf[0..conn.staged],
    );
    try std.testing.expectEqual(@as(u64, 1), worker.frames_served);
}

test "zix tcp: UringWorker, dispatch coalesces replies of two frames" {
    var worker = testWorker(testEchoFrame);
    var buf: [64]u8 = undefined;
    var send_buf: [64]u8 = undefined;
    var conn = testConn(&buf, &send_buf, &.{ 0, 0, 0, 1, 'a', 0, 0, 0, 1, 'b' });

    _ = worker.dispatch(&conn);

    try std.testing.expectEqualSlices(
        u8,
        &.{ 0, 0, 0, 1, 'a', 0, 0, 0, 1, 'b' },
        conn.send_buf[0..conn.staged],
    );
    try std.testing.expectEqual(@as(u64, 2), worker.frames_served);
}

test "zix tcp: UringWorker, dispatch keeps a partial frame at the front" {
    var worker = testWorker(testEchoFrame);
    var buf: [64]u8 = undefined;
    var send_buf: [64]u8 = undefined;
    var conn = testConn(&buf, &send_buf, &.{ 0, 0, 0, 1, 'a', 0, 0, 0, 3, 'b' });

    const outcome = worker.dispatch(&conn);

    try std.testing.expectEqual(FrameOutcome.keep_alive, outcome);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 3, 'b' }, conn.buf[0..conn.filled]);
    try std.testing.expectEqual(@as(u64, 1), worker.frames_served);
}

test "zix tcp: UringWorker, dispatch waits on a partial prefix" {
    var worker = testWorker(testEchoFrame);
    var buf: [64]u8 = undefined;
    var send_buf: [64]u8 = undefined;
    var conn = testConn(&buf, &send_buf, &.{ 0, 0 });

    const outcome = worker.dispatch(&conn);

    try std.testing.expectEqual(FrameOutcome.keep_alive, outcome);
    try std.testing.expectEqual(@as(usize, 2), conn.filled);
    try std.testing.expectEqual(@as(usize, 0), conn.staged);
}

test "zix tcp: UringWorker, dispatch closes on a zero-length frame" {
    var worker = testWorker(testEchoFrame);
    var buf: [64]u8 = undefined;
    var send_buf: [64]u8 = undefined;
    var conn = testConn(&buf, &send_buf, &.{ 0, 0, 0, 0 });

    try std.testing.expectEqual(FrameOutcome.close, worker.dispatch(&conn));
}

test "zix tcp: UringWorker, dispatch closes on a frame past buf" {
    var worker = testWorker(testEchoFrame);
    var buf: [64]u8 = undefined;
    var send_buf: [64]u8 = undefined;
    var conn = testConn(&buf, &send_buf, &.{ 0, 0, 0, 61 });

    try std.testing.expectEqual(FrameOutcome.close, worker.dispatch(&conn));
}

test "zix tcp: UringWorker, dispatch serves frames before a bad one" {
    var worker = testWorker(testEchoFrame);
    var buf: [64]u8 = undefined;
    var send_buf: [64]u8 = undefined;
    var conn = testConn(&buf, &send_buf, &.{ 0, 0, 0, 1, 'a', 0, 0, 0, 0 });

    const outcome = worker.dispatch(&conn);

    try std.testing.expectEqual(FrameOutcome.close, outcome);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 1, 'a' }, conn.send_buf[0..conn.staged]);
}

test "zix tcp: UringWorker, dispatch clears the sink after the batch" {
    var worker = testWorker(testCountFrame);
    var buf: [64]u8 = undefined;
    var send_buf: [64]u8 = undefined;
    var conn = testConn(&buf, &send_buf, &.{ 0, 0, 0, 1, 'a' });

    _ = worker.dispatch(&conn);

    try std.testing.expectEqual(@as(?*RespSink, null), frame.tl_resp_sink);
}

test "zix tcp: UringWorker, dispatch closes when an oversize reply fails" {
    var worker = testWorker(testEchoFrame);
    var buf: [64]u8 = undefined;
    var send_buf: [4]u8 = undefined;
    var conn = testConn(&buf, &send_buf, &.{ 0, 0, 0, 2, 'h', 'i' });

    try std.testing.expectEqual(FrameOutcome.close, worker.dispatch(&conn));
}

test "zix tcp: UringWorker, init and deinit release the ring and slots" {
    var worker = Self.init(
        std.testing.allocator,
        testConfig(),
        -1,
        testCountFrame,
    ) catch |err| switch (err) {
        // A sandbox without io_uring cannot run this test.
        error.ZixTcp_UringWorker_SetupFailed => return error.SkipZigTest,
        else => return err,
    };
    defer worker.deinit();

    try std.testing.expectEqual(@as(usize, 1024), worker.slots.len);
    try std.testing.expectEqual(@as(usize, 4 * 1024), worker.recv_buf_size);
    try std.testing.expectEqual(@as(usize, 64 * 1024), worker.send_buf_size);
}

test "zix tcp: UringWorker, service serves frames over a loopback listener" {
    // A sandbox without io_uring cannot run this test.
    if (!testRingAvailable()) return error.SkipZigTest;

    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var listener = try address.listen(std.testing.io, .{});
    defer listener.deinit(std.testing.io);

    var stop = std.atomic.Value(bool).init(false);
    var future = try std.testing.io.concurrent(testServe, .{
        listener.socket.handle,
        &stop,
    });

    const client = try listener.socket.address.connect(std.testing.io, .{
        .mode = .stream,
    });

    var write_buf: [64]u8 = undefined;
    var stream_writer = client.writer(std.testing.io, &write_buf);
    const sent = frame.writeFrame(&stream_writer.interface, "ring");

    var read_buf: [64]u8 = undefined;
    var stream_reader = client.reader(std.testing.io, &read_buf);
    var out: [16]u8 = undefined;
    const reply = frame.readFrame(&stream_reader.interface, &out);

    client.close(std.testing.io);
    stop.store(true, .release);
    const served = future.await(std.testing.io);

    try sent;
    try served;
    try std.testing.expectEqualStrings("ring", try reply);
}

test "zix tcp: UringWorker, handleAccept waits before the next accept when out of descriptors" {
    if (!testRingAvailable()) return error.SkipZigTest;

    var worker = try Self.init(std.testing.allocator, testConfig(), -1, testCountFrame);
    defer worker.deinit();

    worker.accept_pause.log_after_ms = std.math.maxInt(u64);
    worker.handleAccept(testFailedAccept(.MFILE));

    try std.testing.expectEqual(linux.IORING_OP.TIMEOUT, try testStagedOp(&worker.ring));
}

test "zix tcp: UringWorker, handleAccept accepts again at once after a lost client" {
    if (!testRingAvailable()) return error.SkipZigTest;

    var worker = try Self.init(std.testing.allocator, testConfig(), -1, testCountFrame);
    defer worker.deinit();

    worker.handleAccept(testFailedAccept(.CONNABORTED));

    try std.testing.expectEqual(linux.IORING_OP.ACCEPT, try testStagedOp(&worker.ring));
}

