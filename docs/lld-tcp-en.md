# LLD: zix.Tcp (raw stream)

Internal implementation details. For the design see [`docs/hld-tcp-en.md`](hld-tcp-en.md) and ADR-022.

---

## Server.zig

### Fields and constructors

```zig
config: Config,
handler: ?HandlerFn = null,     // set by init and initArgs
frame_fn: ?FrameFn = null,      // set by initFramed and initFramedArgs

pub fn init(comptime handler: HandlerFn, config: Config) Error!Self
pub fn initArgs(comptime handler: HandlerFn, config: Config, args: std.process.Args) Error!Self
pub fn initFramed(comptime frame_fn: FrameFn, config: Config) Error!Self
pub fn initFramedArgs(comptime frame_fn: FrameFn, config: Config, args: std.process.Args) Error!Self
pub fn deinit(self: *Self) void        // no-op
pub fn run(self: *const Self) Error!void
```

`Server` is a plain struct, not a generic factory. The callback is stored as a runtime field, and exactly one of `handler` and `frame_fn` is set. The `comptime` parameter on each constructor keeps the old call sites unchanged. Every constructor returns `ZixTcp_Server_PortNotConfigured` when `config.port` is 0. The `Args` variants run `args.applyServerArgs` first, so a `--port 0` override is rejected too.

### run()

```
gateDispatchModel(config)         <- rejects IOCP, KQUEUE, and EPOLL / URING off Linux, logs why
ignoreSigpipe()
switch config.dispatch_model:
    .ASYNC -> dispatch/async.run(config, handler, frame_fn)
    .EPOLL -> dispatch/epoll.run(config, handler, frame_fn)
    .URING -> frame_fn set: dispatch/uring.run(config, frame_fn)
              handler set:  dispatch/epoll.run(config, handler, null)
```

The model gate is inline in `Server.zig`, written as an exhaustive switch over `DispatchModel`, so a new model fails to compile until it gets its own arm.

### Error translation

Each dispatch module owns its error set. `run()` translates it once, with the same condition name:

| Dispatch error | Server error |
| :- | :- |
| `ZixTcp_Async_ResolveFailed`, `ZixTcp_Epoll_ResolveFailed`, `ZixTcp_Uring_ResolveFailed` | `ZixTcp_Server_ResolveFailed` |
| `ZixTcp_Async_ListenFailed`, `ZixTcp_Epoll_ListenFailed`, `ZixTcp_Uring_ListenFailed` | `ZixTcp_Server_ListenFailed` |
| `ZixTcp_Epoll_Unsupported`, `ZixTcp_Uring_Unsupported` | `ZixTcp_Server_Unsupported` |
| `ZixTcp_Epoll_OutOfMemory`, `ZixTcp_Uring_OutOfMemory` | `ZixTcp_Server_OutOfMemory` |
| `ZixTcp_Epoll_SpawnFailed`, `ZixTcp_Uring_SpawnFailed` | `ZixTcp_Server_SpawnFailed` |
| `ZixTcp_Epoll_SetupFailed`, `ZixTcp_Uring_SetupFailed` | `ZixTcp_Server_SetupFailed` |

---

## Config.zig

```zig
io: std.Io,
ip: []const u8,
port: u16,
dispatch_model: DispatchModel,              // required, the shared Model enum
kernel_backlog: u31 = 4096,
workers: usize = 0,                          // 0 -> one per CPU, .ASYNC ignores it
worker_stack_size_bytes: usize = 512 * 1024, // .EPOLL and .URING worker threads
reuseport_cbpf: bool = false,                // reserved, no model reads it
max_recv_buf: usize = 4 * 1024,              // .URING per-connection receive buffer
uring_send_buf_size: usize = 64 * 1024,      // .URING per-connection send buffer
uring_max_conns_per_worker: usize = 1 << 16, // .URING slot table size
recv_timeout_ms: u32 = 0,                    // SO_RCVTIMEO, 0 disables it
send_timeout_ms: u32 = 0,                    // SO_SNDTIMEO, 0 disables it
logger: ?*Logger = null,
```

`DispatchModel` is the shared `src/zix/shared/dispatch.zig` `Model`, re-exported as `zix.Tcp.DispatchModel`. It also has `IOCP` and `KQUEUE`, which `zix.Tcp` rejects.

`max_recv_buf` only sizes the `.URING` connection buffer. `echoHandler` keeps its own 4096 byte cap, and the blocking frame loop caps at `FRAME_MAX_PAYLOAD`.

---

## args.zig

```zig
pub fn applyServerArgs(config: Config, args: std.process.Args) Config
```

```
skip argv[0]
loop over the rest:
    "--ip"   -> config.ip = next value (when present)
    "--port" -> config.port = parseInt(u16, next value), a bad value keeps the old port
```

Unknown flags are skipped, a repeated flag keeps the last value. The `ip` slice points into the process arguments. On Windows and WASI the config is returned as is, because `std.process.Args.Iterator.init` needs an allocator there.

---

## handler.zig

```zig
pub const HandlerFn = *const fn (stream: std.Io.net.Stream, io: std.Io) void;
pub fn echoHandler(stream: std.Io.net.Stream, io: std.Io) void
```

```
defer stream.close(io)
read_buf, write_buf [4096 + 4]u8, payload_buf [4096]u8 on the stack
loop:
    payload = frame.readFrame(reader, payload_buf)   <- Empty, TooLarge, Closed, ReadFailed end the loop
    frame.writeFrame(writer, payload)                 <- writes prefix and payload, then flushes
```

No heap allocation. A zero-length frame or a frame larger than 4096 bytes closes the connection.

---

## frame.zig

```zig
pub const FrameFn = *const fn (payload: []const u8, fd: std.posix.fd_t) void;
pub const FRAME_LEN_PREFIX: usize = 4;
pub const FRAME_MAX_PAYLOAD: usize = 1 << 20;
pub threadlocal var tl_resp_sink: ?*RespSink = null;

pub fn readFrame(reader: *std.Io.Reader, buf: []u8) Error![]u8
pub fn writeFrame(writer: *std.Io.Writer, payload: []const u8) Error!void
pub fn writeAllDirectFD(fd: std.posix.fd_t, data: []const u8) Error!void
pub fn writeAllFD(fd: std.posix.fd_t, data: []const u8) Error!void
pub fn frameRespond(fd: std.posix.fd_t, payload: []const u8) Error!void
```

| Function | Behavior |
| :- | :- |
| `readFrame` | reads the 4-byte big-endian length, rejects 0 (`Empty`) and a length past `buf.len` (`TooLarge`), then reads the payload |
| `writeFrame` | writes the prefix and the payload, then flushes. A payload past the u32 max is `TooLarge` |
| `writeAllDirectFD` | POSIX `write` loop, retries `EINTR`, any other failure or a 0-byte write is `BrokenPipe` |
| `writeAllFD` | appends to `tl_resp_sink` when one is installed for the same fd, otherwise `writeAllDirectFD` |
| `frameRespond` | the `FrameFn` reply helper: prefix then payload through `writeAllFD` |

`Error` members: `ZixTcp_Frame_Closed`, `ZixTcp_Frame_ReadFailed`, `ZixTcp_Frame_WriteFailed`, `ZixTcp_Frame_BrokenPipe`, `ZixTcp_Frame_Empty`, `ZixTcp_Frame_TooLarge`.

`tl_resp_sink` is set by the `.URING` worker around each batch of `FrameFn` calls, and by the blocking frame loop around each call. A `FrameFn` that writes to another connection skips the sink, so those bytes reach that connection.

---

## RespSink.zig

```zig
fd: std.posix.fd_t,
buf: []u8,          // the connection send_buf, owned by the worker
len: usize = 0,
failed: bool = false,

pub fn append(self: *Self, bytes: []const u8) void
pub fn flush(self: *Self) void
```

- `append` copies into `buf`. When the bytes do not fit the space left, it flushes first.
- Bytes larger than `buf` flush the staged bytes, then go straight to the fd. This is safe only because the ring keeps a connection half-duplex.
- A failed direct write sets `failed`. The worker reads it after the batch and closes the connection.

---

## ConnArgs.zig

```zig
io: std.Io,
stream: std.Io.net.Stream,
handler: ?HandlerFn = null,
frame_fn: ?FrameFn = null,
logger: ?*Logger = null,
```

Passed by value to the io task of one accepted connection. When both callbacks are set, `frame_fn` wins.

---

## connection.zig

```zig
pub fn applyConnTimeout(sock_fd: std.posix.socket_t, recv_ms: u32, send_ms: u32) void
pub fn getPeerAddr(fd: std.posix.fd_t, buf: []u8) []const u8
pub fn dispatchConn(args: ConnArgs) void
```

### dispatchConn()

```
peer  = getPeerAddr(stream fd)               <- "1.2.3.4:5678" or "-"
start = std.Io.Timestamp.now(io, .awake)
setNoDelay(stream fd)                        <- best effort, not on Windows
frame_fn set -> serveFrames(stream, io, frame_fn)   <- closes the stream
handler set  -> handler(stream, io)                 <- the handler closes the stream
neither      -> stream.close(io)
logger set   -> logger.conn(peer, elapsed ms, null)
```

### serveFrames() (private)

The blocking frame loop of a `FrameFn` server on `.ASYNC` and `.EPOLL`. A `FrameFn` server on `.URING` never reaches it, the ring parses frames itself.

```
defer stream.close(io)
payload_buf = smp_allocator.alloc(FRAME_MAX_PAYLOAD)   <- out of memory drops the connection
sink = RespSink{ fd, 4 KiB stack buffer }              <- flushed when the loop ends
loop:
    no whole frame buffered -> sink.flush()             <- replies leave before a read may wait
    payload = frame.readFrame(reader, payload_buf)      <- any error ends the loop
    frame_fn(payload, fd) with tl_resp_sink = &sink
```

The replies to frames that arrived together leave in one write. Without `TCP_NODELAY` and the sink, `frameRespond` made two small writes, and the kernel held the second one until the client acknowledged the first (about 40 ms per reply).

### applyConnTimeout()

Sets `SO_RCVTIMEO` and `SO_SNDTIMEO` from milliseconds. 0 leaves that option untouched. A failed `setsockopt` is ignored on purpose: the connection is still served. No-op on Windows.

---

## log.zig

```zig
pub fn logSystem(config: Config, level: Logger.Level, comptime fmt: []const u8, args: anytype) void
```

Routes to `config.logger.system(level, "tcp", ...)`, or to `std.log` at the same level when there is no logger.

---

## dispatch/async.zig

```zig
pub fn run(config: Config, handler: ?HandlerFn, frame_fn: ?FrameFn) Error!void
```

```
address = IpAddress.resolve(io, ip, port)       <- ZixTcp_Async_ResolveFailed
server  = address.listen(io, .{ .mode = .stream, .protocol = .tcp,
                                .reuse_address = true, .kernel_backlog })   <- ZixTcp_Async_ListenFailed
defer server.deinit(io)
group: std.Io.Group, defer group.cancel(io)
loop:
    stream = server.accept(io)
        Canceled, SocketNotListening -> return
        other error                  -> log WARN, keep accepting (after 10 ms when
                                        out of descriptors or memory)
    applyConnTimeout(stream fd, recv_timeout_ms, send_timeout_ms)
    group.concurrent(io, dispatchConn, ConnArgs)    <- ConcurrencyUnavailable runs it inline
```

The group frees each task when it returns, and cancels the tasks still open when `run()` returns.

---

## dispatch/epoll.zig

```zig
pub fn run(config: Config, handler: ?HandlerFn, frame_fn: ?FrameFn) Error!void
```

```
workers = config.workers, 0 -> std.Thread.getCpuCount()
address = resolve(ip, port)                        <- ZixTcp_Epoll_ResolveFailed
bind one listener per worker (reuse_address = true) <- ZixTcp_Epoll_ListenFailed, binds closed again
stop, failed: std.atomic.Value(bool)
spawn workers with stack_size = worker_stack_size_bytes   <- ZixTcp_Epoll_SpawnFailed
log "listening on ip:port (epoll, N workers)"
join every worker
failed -> ZixTcp_Epoll_SetupFailed
```

Per worker (`workerMain`):

```
set the listener non-blocking, epoll_create1, epoll_ctl ADD listener   <- any failure: failSetup
group: std.Io.Group, defer group.cancel(io)
while !stop:
    epoll_wait(events, 512, 1000 ms)
    listener readable -> acceptAll:
        loop accept4(CLOEXEC) until EAGAIN (EINTR and ECONNABORTED retry)
            out of descriptors or memory -> AcceptPause: unwatch the listener for 10 ms
            applyConnTimeout(fd, recv_timeout_ms, send_timeout_ms)
            group.concurrent(io, dispatchConn, ConnArgs)   <- inline when no concurrency is left
```

`failSetup` sets `failed` and `stop`, so one broken worker stops the group within one `epoll_wait` bound. There is no CBPF steering, no CPU pinning, and no group bind report.

---

## dispatch/uring.zig

```zig
pub fn run(config: Config, frame_fn: FrameFn) Error!void
```

Same shape as `dispatch/epoll.zig`: resolve, bind one listener per worker, spawn with `worker_stack_size_bytes`, join, then `failed -> ZixTcp_Uring_SetupFailed`.

Per worker (`workerMain`):

```
worker = UringWorker.init(allocator, config, listener fd, frame_fn)   <- on this thread, failure: failSetup
defer worker.deinit()
worker.service(stop)                                                   <- failure: failSetup
log "uring worker N: M frames served"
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
frame_fn: FrameFn,
recv_buf_size: usize,       // config.max_recv_buf
send_buf_size: usize,       // config.uring_send_buf_size
gen_counter: u24 = 0,
accept_pending: bool = false,
frames_served: u64 = 0,

pub fn init(allocator, config: Config, listener_fd, frame_fn: FrameFn) Error!Self
pub fn deinit(self: *Self) void            // closes and frees every open connection
pub fn service(self: *Self, stop: *std.atomic.Value(bool)) Error!void
```

`Error` members: `ZixTcp_UringWorker_OutOfMemory`, `ZixTcp_UringWorker_MapFailed`, `ZixTcp_UringWorker_SetupFailed`, `ZixTcp_UringWorker_WaitFailed`.

### Ring setup and wait

- `initRing`: 4096 SQ entries, 16384 CQ entries, `SINGLE_ISSUER | DEFER_TASKRUN | CQSIZE | CLAMP`, a plain ring when the kernel rejects the flags.
- `waitOnce`: submit and wait for one completion, bounded by 1 second through `IORING_ENTER_EXT_ARG` when the kernel has it, so the loop sees `stop`.
- `service` drains up to 512 CQEs per pass and routes each by the `user_data` tag.

### user_data codec (private)

```
bits 63..56  OpKind (accept, recv, send, close, accept_resume)
bits 55..32  gen (u24)
bits 31..0   fd (bit cast from i32)
```

`lookup` drops a completion whose slot is empty or whose `gen` differs, so a completion never lands on a connection that reused the same fd.

### Completion handling

| Completion | Action |
| :- | :- |
| accept | close an fd past the slot table, set `TCP_NODELAY`, allocate `Conn` (`buf` = `max_recv_buf`, `send_buf` = `uring_send_buf_size`), stamp `gen`, arm recv. Re-arm the multishot accept when the kernel ends it |
| recv | `res <= 0` begins close. Otherwise add to `filled`, run `dispatch`, then send, close, or arm recv |
| send | a failure begins close. A short send moves `staged_off` and sends the rest. A full send closes when `closing`, otherwise arms recv |
| close | nothing to do |
| accept_resume | the 10 ms pause after an accept without a free descriptor is over, arm the accept again |

### dispatch() (private)

```
sink = RespSink{ fd, send_buf }, frame.tl_resp_sink = &sink (cleared after the batch)
while at least 4 bytes are left:
    len = readInt(u32, big-endian)
    len == 0, len > FRAME_MAX_PAYLOAD, or 4 + len > buf.len -> close after this batch
    not all of the frame is here -> stop
    frame_fn(payload, fd), frames_served += 1
move the trailing partial frame to the front of buf
staged = sink.len
sink.failed -> close
```

### Close

`beginClose` marks the connection `closing` and waits for an in-flight send, or sends the staged replies first. `finishClose` clears the slot, frees the buffers, and submits a ring close, or closes the fd directly when the submission queue is full.

---

###### end of lld-tcp
