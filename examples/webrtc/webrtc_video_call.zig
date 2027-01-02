//! ZIX example webrtc video call
//!
//! ### file: examples/webrtc/webrtc_video_call.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A camera and microphone call between everyone in one room. zix relays the offer,
//! the answer, and the candidates, and no picture or sound ever reaches it.
//!
//! ### note:
//!
//! Load the page at http://localhost:9088/, not at a network address. A browser opens
//! a camera in a secure context only, and a plain http page counts as one on localhost
//! alone. A call between two machines needs the page served over TLS.
//!
//! The room is a mesh: each pair of tabs holds its own connection, so the count grows
//! with the square of the members. webrtc_sfu_broadcast is the shape where one
//! connection per browser is enough.
//!
//! The relay is the one of webrtc_signaling. What makes this a call is in the page.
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
const zix = @import("zix");

// --------------------------------------------------------- //

// Every interface, for a page served over TLS in front of this process.
const IP: []const u8 = "0.0.0.0";
const PORT: u16 = 9088;
// .EPOLL and .URING are one worker per CPU (Linux), .ASYNC runs everywhere.
const DISPATCH_MODEL: zix.Http1.DispatchModel =
    if (builtin.os.tag == .linux) .URING else .ASYNC;
const KERNEL_BACKLOG: u31 = 128;
/// Largest WebSocket frame. An offer with audio, video, and every codec the
/// browser knows is around 6 KB.
const WS_RECV_BUF: usize = 32 * 1024;

// Loaded per request, so an edited page shows up on a browser refresh. The path
// is relative: run this example from the repository root.
const PAGE_PATH: []const u8 = "templates/html/webrtc_video_call.html";
const MAX_PAGE_BYTES: usize = 64 * 1024;

// Room registry bounds. Each member has a fixed slot, so a relay allocates nothing.
const ROOM_ID_MAX: usize = 64;
const MAX_MEMBERS: usize = 64;

/// "No member fd". Windows descriptors are opaque pointers, POSIX are ints.
const NO_FD: std.posix.fd_t =
    if (builtin.os.tag == .windows) std.os.windows.INVALID_HANDLE_VALUE else -1;

// --------------------------------------------------------- //

/// Whether fd is still an open descriptor. fcntl(F_GETFD) on a closed fd fails
/// with EBADF. Windows has no cheap probe, so a member stays until a send fails.
fn fdAlive(fd: std.posix.fd_t) bool {
    if (comptime builtin.os.tag == .windows) return true;

    if (comptime builtin.os.tag == .linux) {
        const rc = std.os.linux.fcntl(fd, std.posix.F.GETFD, 0);

        return std.posix.errno(rc) == .SUCCESS;
    }

    return std.c.fcntl(fd, std.posix.F.GETFD, @as(c_int, 0)) != -1;
}

/// One tab in a room: its fd, and the room it joined.
const Member = struct {
    fd: std.posix.fd_t = NO_FD,
    active: bool = false,
    room_len: usize = 0,
    room_buf: [ROOM_ID_MAX]u8 = undefined,
};

/// Process-wide room registry keyed by fd.
///
/// Note:
/// - Guarded by an atomic spinlock, not std.Io.Mutex: the frame callback has no
///   std.Io handle, and a room can span worker threads.
/// - There is no leave callback. A tab that went is noticed on the next relay.
const Rooms = struct {
    locked: std.atomic.Value(bool) = .init(false),
    members: [MAX_MEMBERS]Member = @splat(.{}),

    fn lock(self: *Rooms) void {
        while (self.locked.cmpxchgWeak(false, true, .acquire, .monotonic) != null) {
            std.atomic.spinLoopHint();
        }
    }

    fn unlock(self: *Rooms) void {
        self.locked.store(false, .release);
    }

    /// Index of the active member on fd. The caller holds the lock.
    fn slotForFd(self: *Rooms, fd: std.posix.fd_t) ?usize {
        for (&self.members, 0..) |*member, index| {
            if (member.active and member.fd == fd) return index;
        }

        return null;
    }

    /// Index of a free slot. A slot of a closed fd counts as free. The caller
    /// holds the lock.
    fn freeSlot(self: *Rooms) ?usize {
        for (&self.members, 0..) |*member, index| {
            if (!member.active or !fdAlive(member.fd)) return index;
        }

        return null;
    }

    /// Put fd in a room. A reused fd overwrites its old entry.
    fn join(self: *Rooms, fd: std.posix.fd_t, room_id: []const u8) void {
        self.lock();
        defer self.unlock();

        const slot = self.slotForFd(fd) orelse self.freeSlot() orelse return;
        const member = &self.members[slot];
        const room_len = @min(room_id.len, ROOM_ID_MAX);

        @memcpy(member.room_buf[0..room_len], room_id[0..room_len]);
        member.room_len = room_len;
        member.fd = fd;
        member.active = true;
    }

    /// Fill out with everyone in the room of fd except fd itself.
    ///
    /// Note:
    /// - The sender is left out on purpose. A tab that gets its own offer back
    ///   answers it as if a second peer had appeared.
    fn others(self: *Rooms, fd: std.posix.fd_t, out: []std.posix.fd_t) usize {
        self.lock();
        defer self.unlock();

        const sender_index = self.slotForFd(fd) orelse return 0;
        const sender = &self.members[sender_index];
        const room_id = sender.room_buf[0..sender.room_len];
        var count: usize = 0;

        for (&self.members) |*member| {
            if (!member.active or member.fd == fd) continue;
            if (!std.mem.eql(u8, member.room_buf[0..member.room_len], room_id)) continue;

            if (!fdAlive(member.fd)) {
                member.active = false;
                continue;
            }
            if (count >= out.len) break;

            out[count] = member.fd;
            count += 1;
        }

        return count;
    }
};

var rooms: Rooms = .{};

/// Answer a JSON error with status.
fn sendError(
    res: *zix.Http1.Response,
    status: zix.Http1.Status.Code,
    body: []const u8,
) !void {
    res.setStatus(status);

    try res.sendJson(body);
}

// --------------------------------------------------------- //

// Every frame goes to the rest of the room, byte for byte and unread.
//
// broadcast, not sendFD: sendFD answers the connection whose frame is being
// handled, and a relay has to reach the others.
fn onFrame(fd: std.posix.fd_t, opcode: u8, payload: []const u8) void {
    var peers: [MAX_MEMBERS]std.posix.fd_t = undefined;
    const count = rooms.others(fd, &peers);
    if (count == 0) return;

    zix.Http1.WebSocket.broadcast(peers[0..count], @fromBackingInt(@intCast(opcode)), payload);
}

// GET /ws/:room-id
// Tabs on the same room id reach each other, and nobody else does. Read the room
// id before serve: after it the connection is a raw WebSocket stream.
fn signalHandler(
    req: *zix.Http1.Request,
    res: *zix.Http1.Response,
    _: *zix.Http1.Context,
) !void {
    if (req.method() != .GET) {
        return sendError(res, .METHOD_NOT_ALLOWED, "{\"error\":\"method not allowed\"}");
    }

    const room_id = req.pathParam("room-id") orelse {
        return sendError(res, .BAD_REQUEST, "{\"error\":\"missing room-id\"}");
    };
    const upgrade = req.header("upgrade") orelse "";
    const key = req.header("sec-websocket-key") orelse "";

    if (!std.ascii.eqlIgnoreCase(upgrade, "websocket") or key.len == 0) {
        return sendError(
            res,
            .BAD_REQUEST,
            "{\"error\":\"not a websocket upgrade request\"}",
        );
    }

    zix.Http1.WebSocket.serve(req.fd, key, onFrame) catch |err| switch (err) {
        error.ZixHttp1_WebSocket_KeyTooLong,
        error.ZixHttp1_WebSocket_NoSpaceLeft,
        error.ZixHttp1_WebSocket_BrokenPipe,
        error.ZixHttp1_WebSocket_HeadBuild,
        => return sendError(
            res,
            .INTERNAL_SERVER_ERROR,
            "{\"error\":\"handshake failed\"}",
        ),
    };

    rooms.join(req.fd, room_id);
}

// GET /
// The page every tab loads.
fn pageHandler(
    _: *zix.Http1.Request,
    res: *zix.Http1.Response,
    ctx: *zix.Http1.Context,
) !void {
    const page = try zix.utils.File.load(ctx.io, ctx.allocator, PAGE_PATH, MAX_PAGE_BYTES);
    defer ctx.allocator.free(page);

    res.setContentType(.TEXT_HTML);

    try res.send(page);
}

// --------------------------------------------------------- //

const Routes = zix.Http1.Router(&[_]zix.Http1.Route{
    .{
        .path = "/ws/:room-id",
        .handler = signalHandler,
        .kind = .PARAM,
    },
    .{
        .path = "/",
        .handler = pageHandler,
    },
});

// Usage (from the repository root):
// zig build zix-example-webrtc
// ./zig-out/bin/zix-example-webrtc_video_call-<triplet>-<mode>
// browser: http://localhost:9088/ in two or more tabs
pub fn main(init: std.process.Init) !void {
    var server = zix.Http1.Server.init(Routes.dispatch, .{
        .io = init.io,
        .ip = IP,
        .port = PORT,
        .dispatch_model = DISPATCH_MODEL,
        .kernel_backlog = KERNEL_BACKLOG,
        .ws_recv_buf = WS_RECV_BUF,
    });
    defer server.deinit();

    std.log.info("webrtc video call on http://localhost:{d}/ (open it in two tabs)", .{PORT});

    try server.run();
}

