# LLD: zix.Fix (internal)

Internal implementation details. For the design see [`docs/hld-fix-en.md`](hld-fix-en.md) and ADR-024.

---

## Server.zig

### Fields and constructor

```zig
config: Config,
handler: ?HandlerFn = null,     // null keeps echo mode

pub fn init(handler: ?HandlerFn, config: Config) Error!Self
pub fn deinit(self: *Self) void        // no-op
pub fn run(self: *const Self) Error!void
```

`Server` is a plain struct, not a generic factory. `init` returns `ZixFix_Server_PortNotConfigured` when `config.port` is 0 and opens no socket.

### run()

```
gateDispatchModel(config)         <- rejects IOCP, KQUEUE, and EPOLL / URING off Linux, logs why
ignoreSigpipe()
opts = serveOpts()                <- logger, default_heartbeat_secs, the three timeouts, handler
switch config.dispatch_model:
    .ASYNC -> dispatch/async.run(config, opts)
    .EPOLL -> dispatch/epoll.run(config, opts)
    .URING -> dispatch/uring.run(config, opts)
```

The model gate is inline in `Server.zig`, written as an exhaustive switch over `DispatchModel`, so a new model fails to compile until it gets its own arm.

### Error translation

Each dispatch module owns its error set. `run()` translates it once, with the same condition name:

| Dispatch error | Server error |
| :- | :- |
| `ZixFix_Async_ResolveFailed`, `ZixFix_Epoll_ResolveFailed`, `ZixFix_Uring_ResolveFailed` | `ZixFix_Server_ResolveFailed` |
| `ZixFix_Async_ListenFailed`, `ZixFix_Epoll_ListenFailed`, `ZixFix_Uring_ListenFailed` | `ZixFix_Server_ListenFailed` |
| `ZixFix_Epoll_Unsupported`, `ZixFix_Uring_Unsupported` | `ZixFix_Server_Unsupported` |
| `ZixFix_Epoll_OutOfMemory`, `ZixFix_Uring_OutOfMemory` | `ZixFix_Server_OutOfMemory` |
| `ZixFix_Epoll_SpawnFailed`, `ZixFix_Uring_SpawnFailed` | `ZixFix_Server_SpawnFailed` |
| `ZixFix_Epoll_SetupFailed`, `ZixFix_Uring_SetupFailed` | `ZixFix_Server_SetupFailed` |

---

## Config.zig and ServeOpts.zig

```zig
// Config.zig
io: std.Io,
ip: []const u8,
port: u16,
comp_id: []const u8,
dispatch_model: DispatchModel,              // required, the shared Model enum
kernel_backlog: u31 = 1024,
workers: usize = 0,                          // 0 -> cpu_affinity.availableCpuCount()
worker_stack_size_bytes: usize = 512 * 1024, // .EPOLL and .URING worker threads
reuseport_cbpf: bool = false,                // CPU steering of the listener group
uring_send_buf_size: usize = 64 * 1024,      // .URING per-connection send buffer
uring_max_conns_per_worker: usize = 1 << 16, // .URING slot table size
default_heartbeat_secs: u32 = 30,
heartbeat_timeout_ms: u32 = 0,
conn_timeout_ms: u32 = 0,
handler_timeout_ms: u32 = 0,
logger: ?*Logger = null,

// ServeOpts.zig
logger: ?*Logger = null,
default_heartbeat_secs: u32 = 30,
heartbeat_timeout_ms: u32 = 0,
conn_timeout_ms: u32 = 0,
handler_timeout_ms: u32 = 0,
handler: ?HandlerFn = null,
```

`ServeOpts` is what every session needs. `Server` copies it from the config once, so the dispatch models and `serveConn` never read `Config` per message.

---

## Wire types: wire.zig, tag.zig, msg_type.zig, Field.zig, BuildField.zig

```zig
pub const SOH: u8 = 0x01;
pub const VERSION: []const u8 = "FIX.4.2";
pub const MAX_FIELDS: usize = 64;
pub const MAX_MSG_SIZE: usize = 8192;

pub const Tag = enum(u16) { Account = 1, ..., NoLegs = 555, _ };   // 55 named tags

// Field.zig and BuildField.zig, same two fields
tag: Tag,
value: []const u8,
```

`msg_type.zig` holds the 44 MsgType strings as file-scope `pub const` values, exported as the `zix.Fix.MsgType` namespace. `Field.value` borrows the receive buffer: it is valid until that buffer moves.

---

## parser.zig

```zig
pub fn trailerStart(buf: []const u8) ?usize
pub fn findMessageEnd(buf: []const u8) ?usize
pub fn parseFields(buf: []const u8, out: []Field) Error!usize
pub fn getField(fields: []const Field, tag: Tag) ?[]const u8
pub fn seqNum(fields: []const Field) u64
```

| Function | Behavior |
| :- | :- |
| `trailerStart` | index of the first `SOH 1 0 =` (the SOH in front of tag 10), or null |
| `findMessageEnd` | from `trailerStart`, the next SOH ends the message. Returns one past it, or null when the trailer is missing or unterminated |
| `parseFields` | `tag=value SOH` pairs in order. A trailing field without its SOH is not parsed. A tag that is not a u16 number is `ZixFix_Parser_BadTag`, a full `out` before the end is `ZixFix_Parser_TooManyFields` |
| `getField` | linear scan, the first field with the tag wins |
| `seqNum` | MsgSeqNum as u64 for the session log, 0 when missing or not a number |

The SOH in front of `10=` keeps a `10=` inside a value from ending the message early.

---

## checksum.zig

```zig
pub fn computeChecksum(buf: []const u8) u8
pub fn verifyChecksum(raw: []const u8) bool
```

- `computeChecksum` adds every byte with a wrapping `u8` add, which is the sum mod 256.
- `verifyChecksum` finds the trailer with `parser.trailerStart`, parses the tag 10 value as `u8` (leading zeros optional, past 255 or non-numeric is false), and compares it with the checksum of every byte up to and including the SOH in front of `10=`.

---

## builder.zig

```zig
pub fn buildMessage(out: []u8, sender: []const u8, target: []const u8, seq: u32,
    msgtype: []const u8, extra: []const BuildField) Error!usize
```

```
body (stack, MAX_MSG_SIZE) = 35=msgtype SOH 49=sender SOH 56=target SOH 34=seq SOH
                             52=20260520-00:00:00 SOH, then tag=value SOH per extra field
out = 8=FIX.4.2 SOH 9=len(body) SOH, then body
out += 10=CCC SOH                <- three digits, checksum of every byte before it
return bytes written
```

The body is built first, so BodyLength is written once with no placeholder patch. Any part that does not fit is `ZixFix_Builder_MessageTooLarge`. SendingTime is the fixed `20260520-00:00:00`, so the output is byte-identical to the old tree.

---

## clock.zig

```zig
pub fn wallClockNs() u64     // CLOCK_REALTIME, RtlGetSystemTimePrecise on Windows
pub fn monotonicMs() u64     // CLOCK_MONOTONIC, the performance counter on Windows
```

Both return 0 when the clock cannot be read. `wallClockNs` is the base of `Context.deadline_ns`. `monotonicMs` stamps `Session.last_activity_ms` on the ring.

---

## Session.zig and Answer.zig

```zig
// Session.zig
seq_out: u32 = 1,                        // MsgSeqNum of the next outgoing message
peer_comp_id: [MAX_COMP_ID]u8 = undefined,
peer_len: usize = 0,                     // 0 until Logon
sent_test_request: bool = false,
last_activity_ms: u64 = 0,               // ring only, monotonic

pub const MAX_COMP_ID: usize = 64;
pub fn peer(self: *const Self) []const u8
pub fn loggedOn(self: *const Self) bool  // peer_len > 0
pub fn remember(self: *Self, sender: []const u8) bool   // false past MAX_COMP_ID

// Answer.zig
bytes: []const u8,                       // one built reply
close: bool = false,                     // close after sending it
label: []const u8,                       // the session() log state
```

One `Session` serves both loops: a stack local in `serveConn`, a field of each ring connection.

---

## admin.zig

```zig
pub fn isAdmin(msgtype: []const u8) bool      // A, 5, 0, 1
pub fn answer(out, session, comp_id, default_heartbeat_secs, fields, msgtype) Error!Answer
pub fn idle(out, session, comp_id) Error!Answer
```

`answer` builds every engine reply. Each reply is built with `comp_id` as sender, `session.peer()` as target, and `session.seq_out`, which then advances.

| MsgType | Reply | label | close |
| :- | :- | :- | :- |
| `A` | `remember(sender)`, then Logon with `98=0` and `108` (peer value or the default) | `Logon` | no |
| `5` | Logout | `Logout` | yes |
| `0` | Heartbeat, with the peer TestReqID when present | `Heartbeat` | no |
| `1` | Heartbeat with `112` (the peer TestReqID, or `0`) | `TestRequest` | no |
| other | echo: the body fields without the envelope (8, 9, 35, 49, 56, 34, 52, 10) | `msg` | no |

`idle` is the heartbeat step: a TestRequest with `112` = the next sequence number and `sent_test_request` set, or Logout with `close` when a TestRequest is already unanswered.

`Error` members: `ZixFix_Admin_CompIdTooLong` (Logon SenderCompID past 64 bytes), `ZixFix_Admin_MessageTooLarge`.

---

## Request.zig, Response.zig, Context.zig

```zig
// Request.zig
fields: []const Field,
pub fn getField(self: Self, tag: Tag) ?[]const u8

// Response.zig
sender_comp_id: []const u8,     // the peer
target_comp_id: []const u8,     // comp_id
_fd: std.posix.fd_t,
_seq_out: *u32,                 // the session sequence
_io: std.Io,
sent: bool = false,
pub fn sendMessage(self: *Self, msg_type: []const u8, extra: []const BuildField) Error!void

// Context.zig
sender_comp_id: []const u8,
target_comp_id: []const u8,
deadline_ns: ?u64 = null,
io: std.Io,
allocator: std.mem.Allocator,   // FixedBufferAllocator over a 4 KiB stack arena
_fd: std.posix.fd_t,
_seq_out: *u32,
pub const ARENA_BYTES: usize = 4096;
```

`sendMessage` builds with `target_comp_id` as sender and `sender_comp_id` as target, advances `_seq_out`, sets `sent`, then writes through `writer.writeAllFD`. A message that was built takes its sequence number even when the write fails. `Error` members: `ZixFix_Response_MessageTooLarge`, `ZixFix_Response_BrokenPipe`.

`Context` deadline helpers saturate instead of wrapping: `setTimeout(ms)` and `withTimeout(ms)` set `wallClockNs() + ms`, `withDeadline` sets an absolute value, and `isExpired` and `timedOut` compare with `wallClockNs()`.

---

## handler.zig and router.zig

```zig
pub const HandlerFn = *const fn (req: *Request, res: *Response, ctx: *Context) anyerror!void;
pub fn invokeHandler(handler_fn: HandlerFn, fields: []const Field, ctx: *Context) void
pub fn runHandler(handler_fn, fields, session: *Session, comp_id, handler_timeout_ms: u32,
    fd, io) void

pub const Route = struct { msg_type: []const u8, handler: HandlerFn, timeout_ms: u32 = 0 };
pub fn Router(comptime routes: []const Route) type   // route_slice, dispatch
```

```
runHandler:
    arena [4096]u8 on the stack, FixedBufferAllocator over it
    ctx = Context{ peer, comp_id, io, arena allocator, fd, &session.seq_out }
    handler_timeout_ms > 0 -> ctx.setTimeout(handler_timeout_ms)
    invokeHandler(handler_fn, fields, &ctx)

invokeHandler:
    req = Request{ fields }, res = Response from ctx
    handler_fn(&req, &res, ctx) error -> res.sent ? nothing
                                          : Reject 35=3, 45=MsgSeqNum (or 0), 58="handler error"

Router.dispatch:
    msgtype = req.getField(.MsgType) or return
    first route with msg_type == msgtype:
        timeout_ms > 0 -> deadline_ns = min(deadline_ns, now + timeout_ms)
        return route.handler(req, res, ctx)
```

The Reject is best effort: a failed write is dropped, there is no one left to tell. `HandlerFn` is the only `anyerror` in the tree.

---

## writer.zig and RespSink.zig

```zig
// writer.zig
pub threadlocal var tl_resp_sink: ?*RespSink = null;
pub fn writeAllDirectFD(fd: std.posix.fd_t, data: []const u8) Error!void
pub fn writeAllFD(io: std.Io, fd: std.posix.fd_t, data: []const u8) Error!void

// RespSink.zig
fd: std.posix.fd_t,
buf: []u8,          // the connection send_buf, owned by the worker
len: usize = 0,
failed: bool = false,
pub fn append(self: *Self, bytes: []const u8) void
pub fn flush(self: *Self) void
```

| Function | Behavior |
| :- | :- |
| `writeAllDirectFD` | POSIX `write` loop, retries `EINTR`, any other failure or a 0-byte write is `ZixFix_Writer_BrokenPipe` |
| `writeAllFD` | appends to `tl_resp_sink` when one is installed (not on Windows), otherwise writes through a `std.Io` stream writer |
| `RespSink.append` | copies into `buf`, flushing first when the bytes do not fit. Bytes larger than `buf` flush, then go straight to the fd |
| `RespSink.flush` | writes the staged bytes. A failed write sets `failed` |

`tl_resp_sink` is set only by the `.URING` worker around one batch. On `serveConn` it stays null, so a handler reply goes straight to the socket.

---

## serve.zig

```zig
pub fn serveConn(stream: std.Io.net.Stream, io: std.Io, comp_id: []const u8,
    opts: ServeOpts) Error!void
```

```
defer stream.close(io)
read buffer [16 KiB], write buffer [8 KiB], session = Session{}
loop:
    nextMessage:
        findMessageEnd(reader.buffered()) -> a whole message is ready
        buffer full                       -> ZixFix_Serve_MessageTooLarge
        budget = heartbeat_timeout_ms, else conn_timeout_ms
        poll.waitReady(fd, budget)        <- Unsupported (Windows) reads and blocks
            timed out: heartbeat off or not logged on -> end
                       otherwise admin.idle, send it, end on Logout
        reader.fillMore()                 <- EndOfStream or ReadFailed ends the session
    sent_test_request = false
    handleMessage(raw):
        parseFields, verifyChecksum, MsgType   <- any failure ends the session
        handler set, not admin, logged on -> runHandler, log "dispatch"
        otherwise admin.answer, write and flush, log the label, close on Logout
    reader.toss(end)
```

Private calls return `Inner = Error || admin.Error`. `serveConn` translates once into `ZixFix_Serve_MessageTooLarge`, `ZixFix_Serve_WriteFailed`, or `ZixFix_Serve_CompIdTooLong`.

---

## ring.zig and RingResult.zig

```zig
pub fn processRing(session: *Session, comp_id, opts: ServeOpts, recv: []const u8, fd, io)
    RingResult
pub fn heartbeatTick(session: *Session, comp_id, fd, now_ms: u64, hb_ms: u32) bool

// RingResult.zig
consumed: usize = 0,
close: bool = false,
served: usize = 0,
```

`processRing` is the same per-message step as `serveConn`, without a reader: it answers every whole message in `recv`, writes through `writer.writeAllFD` (the sink), and stops at the first message that ends the session. `consumed` is the byte count of whole messages, the worker keeps the rest.

`heartbeatTick` does nothing when the timer is off, before Logon, or when the session was active within `hb_ms`. Otherwise it writes `admin.idle` straight to the fd and returns true when that was the Logout, so the worker reaps the session.

---

## ConnArgs.zig, connection.zig, log.zig

```zig
// ConnArgs.zig
io: std.Io,
stream: std.Io.net.Stream,
comp_id: []const u8,
opts: ServeOpts,

pub fn dispatchConn(args: ConnArgs) void
pub fn logSystem(config: Config, level: Logger.Level, comptime fmt: []const u8, args: anytype) void
```

`dispatchConn` runs `serveConn` and drops its error: the session is over and its stream is closed. `logSystem` routes to `config.logger.system(level, "fix", ...)`, or to `std.log` at the same level when there is no logger.

---

## dispatch/async.zig

```zig
pub fn run(config: Config, opts: ServeOpts) Error!void
```

```
address = IpAddress.resolve(io, ip, port)       <- ZixFix_Async_ResolveFailed
server  = address.listen(io, .{ .mode = .stream, .protocol = .tcp,
                                .reuse_address = true, .kernel_backlog })   <- ZixFix_Async_ListenFailed
defer server.deinit(io)
group: std.Io.Group, defer group.cancel(io)
loop:
    stream = server.accept(io)
        Canceled, SocketNotListening -> return
        other error                  -> log WARN, keep accepting (after 10 ms when
                                        out of descriptors or memory)
    group.concurrent(io, dispatchConn, ConnArgs)    <- ConcurrencyUnavailable runs it inline
```

---

## dispatch/epoll.zig

```zig
pub fn run(config: Config, opts: ServeOpts) Error!void
```

```
workers = config.workers, 0 -> cpu_affinity.availableCpuCount()
address = resolve(ip, port)                         <- ZixFix_Epoll_ResolveFailed
bind one listener per worker (reuse_address = true) <- ZixFix_Epoll_ListenFailed, binds closed again
reuseport_cbpf -> reuseport.attachCpuSteering(listener 0, workers), refused: log WARN
spawn workers with stack_size = worker_stack_size_bytes   <- ZixFix_Epoll_SpawnFailed
log "listening on ip:port (epoll, N workers)"
join every worker
failed -> ZixFix_Epoll_SetupFailed
```

Per worker (`workerMain`):

```
cpu_affinity.pinToCpu(worker_id)
set the listener non-blocking, epoll_create1, epoll_ctl ADD listener   <- any failure: failSetup
group: std.Io.Group, defer group.cancel(io)
while !stop:
    epoll_wait(events, 512, 1000 ms)
    listener readable -> acceptAll:
        loop accept4(CLOEXEC) until EAGAIN (EINTR and ECONNABORTED retry)
            out of descriptors or memory -> AcceptPause: unwatch the listener for 10 ms
            group.concurrent(io, dispatchConn, ConnArgs)   <- inline when no concurrency is left
log "epoll worker N: M conns accepted"
```

`failSetup` sets `failed` and `stop`, so one broken worker stops the group within one `epoll_wait` bound.

---

## dispatch/uring.zig

```zig
pub fn run(config: Config, opts: ServeOpts) Error!void
```

Same shape as `dispatch/epoll.zig`: resolve, bind one listener per worker, CPU steering, spawn with `worker_stack_size_bytes`, join, then `failed -> ZixFix_Uring_SetupFailed`.

Per worker (`workerMain`):

```
cpu_affinity.pinToCpu(worker_id)
worker = UringWorker.init(allocator, config, listener fd, opts)   <- on this thread, failure: log, failSetup
defer worker.deinit()
worker.service(stop)                                               <- failure: log, failSetup
log "uring worker N: M messages served"
```

The ring is built on the worker thread because it is created with `IORING_SETUP_SINGLE_ISSUER`. There is no fallback to `.EPOLL`: a ring that cannot be created fails the run.

---

## dispatch/UringWorker.zig

### Fields

```zig
ring: IoUring,
slots: []?*Conn,            // fd-indexed, demand-paged (slab.mapZeroedSlots)
listener_fd: std.posix.fd_t,
allocator: std.mem.Allocator,
comp_id: []const u8,
opts: ServeOpts,
io: std.Io,
send_buf_size: usize,       // config.uring_send_buf_size
hb_ms: u32,                 // opts.heartbeat_timeout_ms, 0 = no timer
hb_timespec: linux.kernel_timespec,
gen_counter: u24 = 0,
accept_pending: bool = false,
timeout_pending: bool = false,
messages_served: u64 = 0,

pub fn init(allocator, config: Config, listener_fd, opts: ServeOpts) Error!Self
pub fn deinit(self: *Self) void            // ring first, then every open connection
pub fn service(self: *Self, stop: *std.atomic.Value(bool)) Error!void
```

`Error` members: `ZixFix_UringWorker_OutOfMemory`, `ZixFix_UringWorker_MapFailed`, `ZixFix_UringWorker_SetupFailed`, `ZixFix_UringWorker_WaitFailed`.

The private `Conn` holds `fd`, `gen`, `buf` (64 KiB receive buffer), `filled`, `send_buf`, `staged`, `staged_off`, `inflight`, `closing`, and the connection `Session`.

### Ring setup and wait

- `initRing`: 4096 SQ entries, 16384 CQ entries, `SINGLE_ISSUER | DEFER_TASKRUN | CQSIZE | CLAMP`, a plain ring when the kernel rejects the flags.
- `waitOnce`: submit and wait for one completion, bounded by 1 second through `IORING_ENTER_EXT_ARG` when the kernel has it, so the loop sees `stop`.
- `service` arms the multishot accept and the heartbeat timeout, then drains up to 512 CQEs per pass and routes each by the `user_data` tag. A failed accept or timeout arm is retried on the next pass. When an accept ends for lack of descriptors or memory, a 10 ms timeout (`accept_resume`) arms the next one.

### user_data codec (private)

```
bits 63..56  OpKind (accept, recv, send, close, timeout, accept_resume)
bits 55..32  gen (u24)
bits 31..0   fd (bit cast from i32)
```

`lookup` drops a completion whose slot is empty or whose `gen` differs, so a completion never lands on a connection that reused the same fd.

### Completion handling

| Completion | Action |
| :- | :- |
| accept | close an fd past the slot table, set `TCP_NODELAY`, allocate `Conn`, stamp `gen`, arm recv. Re-arm the multishot accept when the kernel ends it |
| recv | `res <= 0` or `closing` begins close. Otherwise add to `filled`, stamp `last_activity_ms`, clear `sent_test_request`, run `dispatch`, then send, close, or arm recv |
| send | a failure begins close. A short send moves `staged_off` and sends the rest. A full send closes when `closing`, otherwise arms recv |
| timeout | `heartbeatTick` on every open session, `reap` the ones it logs out, re-arm the timer |
| close | nothing to do |
| accept_resume | the 10 ms pause after an accept without a free descriptor is over, arm the accept again |

### dispatch() (private)

```
sink = RespSink{ fd, send_buf }, writer.tl_resp_sink = &sink (cleared after the batch)
result = ring.processRing(&conn.session, comp_id, opts, buf[0..filled], fd, io)
messages_served += result.served
move the bytes after result.consumed to the front of buf
staged = sink.len
result.close or sink.failed -> close after the staged replies are sent
```

A connection whose buffer fills without a whole message is closed when the next recv is armed.

### Close

`beginClose` marks the connection `closing` and waits for an in-flight send, or sends the staged replies first. `finishClose` clears the slot, frees the buffers, and submits a ring close, or closes the fd directly when the submission queue is full. `reap` (heartbeat Logout) only sets `closing` and shuts the socket down: the pending recv then completes with 0 and frees the connection, so no buffer is freed under a kernel operation.

---

###### end of lld-fix
