# HLD: zix.Tcp (raw stream)

Raw TCP stream server. A generic byte stream over IP, with a length-prefixed frame format for the built-in handler and the framed path. A server is built in one of two shapes: a per-connection `HandlerFn` that owns the stream, or a per-frame `FrameFn` that the engine calls once per frame. The `FrameFn` shape is the only one that runs natively on the io_uring ring (`.URING`).

The TCP client is no longer part of `zix.Tcp`. It moves to `zix.Client.Tcp`, which is not ported yet.

---

## Status

Server implemented. Client not ported yet (`zix.Client.Tcp`). See ADR-022 for the original design rationale.

---

## Goals

- Explicit over implicit: same config and dispatch model pattern as `zix.Http1`.
- The caller owns the handler: `HandlerFn = *const fn (stream: std.Io.net.Stream, io: std.Io) void`, the same shape as `zix.Uds.HandlerFn`.
- One frame wire format, shared by `echoHandler`, the blocking frame loop, and the ring worker (`frame.zig`).
- `.ASYNC` on every platform, `.EPOLL` and `.URING` on Linux. `run()` rejects a model the target cannot run with `ZixTcp_Server_DispatchModelUnsupported`, before anything binds.
- `initArgs` and `initFramedArgs` override `--ip` and `--port` at runtime, without a rebuild.
- No cross-protocol dependencies: the files in `src/zix/tcp/` do not import `http1/` or `http2/`.

---

## Source Layout

```
src/zix/tcp
|
|___/dispatch
|   |___UringWorker.zig      (one io_uring ring: accept, recv, frame parse, send)
|   |___async.zig            (.ASYNC: one accept loop, one io task per connection)
|   |___epoll.zig            (.EPOLL: shared-nothing epoll workers)
|   |___uring.zig            (.URING framed: bind, spawn, and join the ring workers)
|
|___/http1                   (zix.Http1, a separate engine)
|___/http2                   (zix.Http2 and zix.Grpc, separate engines)
|___Config.zig               (server config, exported as ServerConfig)
|___ConnArgs.zig             (what one accepted connection needs)
|___RespSink.zig             (coalescing reply buffer of the frame loops)
|___Server.zig               (Server: init variants, model gate, run)
|___Tcp.zig                  (namespace: zix.Tcp)
|___args.zig                 (--ip and --port overrides)
|___connection.zig           (serve one connection, socket timeouts, peer name)
|___frame.zig                (frame wire format, FrameFn, frameRespond)
|___handler.zig              (HandlerFn, echoHandler)
|___log.zig                  (lifecycle lines to the logger or std.log)
```

Export from `src/zix/lib.zig`:

```zig
pub const Tcp = @import("tcp/Tcp.zig");
```

---

## Public API

| Symbol | Type | Description |
| :- | :- | :- |
| `zix.Tcp.Server` | struct | `init(handler, config)`, `initArgs(handler, config, args)`, `initFramed(frame_fn, config)`, `initFramedArgs(frame_fn, config, args)`, then `run()` and `deinit()`. Fields: `config`, `handler`, `frame_fn` |
| `zix.Tcp.ServerConfig` | struct | `io`, `ip`, `port`, `dispatch_model` (required), `kernel_backlog` (4096), `workers` (0), `worker_stack_size_bytes` (512 KiB), `reuseport_cbpf` (false, reserved), `max_recv_buf` (4096), `uring_send_buf_size` (64 KiB), `uring_max_conns_per_worker` (65536), `recv_timeout_ms` (0), `send_timeout_ms` (0), `logger` (null) |
| `zix.Tcp.DispatchModel` | enum(u8) | The shared model enum: `ASYNC=0`, `EPOLL=1`, `URING=2`, `IOCP=3`, `KQUEUE=4`. TCP runs `ASYNC`, `EPOLL`, and `URING` |
| `zix.Tcp.HandlerFn` | type | `*const fn (stream: std.Io.net.Stream, io: std.Io) void` (per connection, owns and closes the stream) |
| `zix.Tcp.FrameFn` | type | `*const fn (payload: []const u8, fd: std.posix.fd_t) void` (per frame, never owns the connection) |
| `zix.Tcp.frameRespond` | fn | `fn (fd: std.posix.fd_t, payload: []const u8) Error!void`: sends one length-prefixed reply from a `FrameFn` |
| `zix.Tcp.echoHandler` | fn | Built-in `HandlerFn`: reads length-prefixed frames and echoes each back. Passed explicitly to `init` |

Removed from the old surface:

| Old symbol | Now |
| :- | :- |
| `zix.Tcp.Client`, `zix.Tcp.ClientConfig` | `zix.Client.Tcp`, `zix.Client.Tcp.Config` (not ported yet) |
| `zix.Tcp.Http` | dropped, it pointed at the legacy HTTP engine |

---

## Constructors

`zix.Tcp.Server` is a plain struct with four constructors: two callback shapes, each with a plain and a CLI-arg variant.

| Constructor | Callback shape | Extra |
| :- | :- | :- |
| `init(handler, config)` | per-connection `HandlerFn` (owns the stream, may block) | sets `handler` |
| `initArgs(handler, config, args)` | per-connection `HandlerFn` | applies `--ip` and `--port` from `args` first |
| `initFramed(frame_fn, config)` | per-frame `FrameFn` (never owns the connection) | sets `frame_fn`, the only shape that runs on the `.URING` ring |
| `initFramedArgs(frame_fn, config, args)` | per-frame `FrameFn` | applies `--ip` and `--port` from `args` first |

- Each constructor sets exactly one of `handler` and `frame_fn`. The callback is a runtime field, the `comptime` parameter is kept so existing call sites do not change.
- Every constructor returns `ZixTcp_Server_PortNotConfigured` when the final port is 0. No socket is opened before `run()`.
- `io` is a config field, so `run()` takes no argument.
- `initFramed` is a different contract, not a convenience wrapper. A `HandlerFn` owns the socket and blocks on reads, which a single-threaded completion loop cannot drive. A `FrameFn` only gets one payload and replies through `frameRespond`, so the ring can run it.

---

## Frame Format

`echoHandler`, the blocking frame loop, and the ring worker all use one length-prefixed frame:

```
[ u32 payload_len, 4 bytes, big-endian (network byte order) ]
[ payload bytes, payload_len bytes ]
```

Big-endian is the network byte order, the usual choice for a wire protocol. `zix.Uds` uses the same frame format.

When a frame closes the connection:

| Path | Closes when |
| :- | :- |
| `echoHandler` | `payload_len == 0` or `payload_len > 4096` |
| frame loop (`FrameFn` on `.ASYNC` and `.EPOLL`) | `payload_len == 0` or `payload_len > FRAME_MAX_PAYLOAD` (1 MiB) |
| ring worker (`FrameFn` on `.URING`) | `payload_len == 0`, `payload_len > FRAME_MAX_PAYLOAD`, or `4 + payload_len > max_recv_buf` |

---

## Dispatch Models

| Model | `HandlerFn` server | `FrameFn` server | Platform |
| :- | :- | :- | :- |
| `.ASYNC` | one accept loop, one io task per connection | same, the task runs the frame loop | every platform |
| `.EPOLL` | shared-nothing epoll workers, one io task per connection | same, the task runs the frame loop | Linux |
| `.URING` | runs on the `.EPOLL` model | one io_uring ring per worker | Linux |
| `.IOCP`, `.KQUEUE` | rejected | rejected | not supported by `zix.Tcp` |

### ASYNC

One accept loop hands each connection to a concurrent io task. `workers` is ignored.

```mermaid
flowchart TD
    A["server.run()"] --> B["resolve and listen on ip:port"]
    B --> C["accept loop"]
    C --> D["stream = accept(io)"]
    D --> E["applyConnTimeout"]
    E --> F["group.concurrent(dispatchConn)"]
    F --> C
    F --> G["handler(stream, io) or frame loop"]
    G --> H["stream closed"]
```

- When the io has no concurrency left, the connection runs inline on the accept loop.
- Every connection sets `TCP_NODELAY`. The replies of a `FrameFn` to frames that arrived together leave in one write, under every model.
- An accept failure is logged and the loop keeps accepting. When descriptors or memory run out, the next accept waits 10 ms. A canceled or shut down listener ends `run()`, and the open connections are canceled with it.

### EPOLL

Shared-nothing: each worker owns one `SO_REUSEPORT` listener and one epoll instance, and the kernel spreads new connections across the listeners.

- All listeners bind in `run()` before any worker starts, so a bind failure returns from `run()` as `ZixTcp_Server_ListenFailed`.
- A worker only accepts. Each accepted connection runs as an io task, so a long connection never blocks the accept loop.
- `workers = 0` means one worker per CPU (`std.Thread.getCpuCount`). Each worker thread uses `worker_stack_size_bytes`.
- When descriptors or memory run out, the worker leaves its listener alone for 10 ms and the open connections go on. Waiting clients stay in the kernel backlog. A WARN line is logged at most once per second per listener. `.URING` does the same.
- A worker that cannot set up its epoll loop stops the whole group, and `run()` returns `ZixTcp_Server_SetupFailed`.

### URING (framed path only)

A `HandlerFn` cannot run on a single-threaded completion loop, so a `HandlerFn` server on `.URING` runs on the `.EPOLL` model. A `FrameFn` server runs natively: one ring and one `SO_REUSEPORT` listener per worker.

```mermaid
flowchart TD
    A["multishot accept"] --> B["recv into the connection buffer"]
    B --> C["parse every whole frame"]
    C --> D["frame_fn(payload, fd) per frame"]
    D --> E["replies staged in RespSink"]
    E --> F{"replies staged?"}
    F -- yes --> G["one send for the batch"]
    F -- no --> B
    G --> B
```

- One connection is half-duplex: while a send is in flight no recv is armed.
- There is no fallback. When a ring cannot be created (seccomp, `RLIMIT_MEMLOCK`, an old kernel), `run()` returns `ZixTcp_Server_SetupFailed`.
- The ring path does not apply `recv_timeout_ms` and `send_timeout_ms`.

---

## Server Lifecycle

```mermaid
flowchart TD
    A["Server.init / initFramed"] --> B{"port == 0?"}
    B -- yes --> X["ZixTcp_Server_PortNotConfigured"]
    B -- no --> C["server.run()"]
    C --> D{"model runs on this target?"}
    D -- no --> Y["ZixTcp_Server_DispatchModelUnsupported"]
    D -- yes --> E["ignore SIGPIPE"]
    E --> F["dispatch model: bind, accept, serve"]
    F --> G["run() returns, resources released"]
```

- `init` and `initFramed` only check the config. No socket is opened.
- `run()` binds, starts the accept loop or the workers, and blocks.
- `deinit()` is a no-op. `run()` releases its listeners and workers when it returns.

---

## Connection Lifecycle

```mermaid
sequenceDiagram
    participant P as Peer
    participant S as Server
    participant T as Connection task

    P->>S: TCP connect (ip:port)
    S->>T: io task (HandlerFn or frame loop)
    Note over S: back to accept at once

    loop frame loop
        P->>T: [u32 BE len][payload bytes]
        T->>P: [u32 BE len][reply bytes]
    end

    P->>T: connection close
    T->>T: stream closed, conn line logged
```

---

## Error Handling

`zix.Tcp.Server.Error`:

| Error | Source | Meaning |
| :- | :- | :- |
| `ZixTcp_Server_PortNotConfigured` | `init` variants | the final `config.port` is 0 |
| `ZixTcp_Server_DispatchModelUnsupported` | `run()` | `config.dispatch_model` cannot run on this target |
| `ZixTcp_Server_Unsupported` | `run()` | the epoll or uring model is not available on this target |
| `ZixTcp_Server_ResolveFailed` | `run()` | `config.ip` is not an IP address |
| `ZixTcp_Server_ListenFailed` | `run()` | bind or listen failed |
| `ZixTcp_Server_OutOfMemory` | `run()` | no memory for the worker tables (`.EPOLL`, `.URING`) |
| `ZixTcp_Server_SpawnFailed` | `run()` | a worker thread could not start |
| `ZixTcp_Server_SetupFailed` | `run()` | a worker could not set up its epoll loop or io_uring ring |

`frameRespond` returns `zix.Tcp` frame errors: `ZixTcp_Frame_BrokenPipe` when the write fails, `ZixTcp_Frame_TooLarge` when the payload does not fit the u32 length prefix.

---

## Socket Timeouts

`recv_timeout_ms` and `send_timeout_ms` (default 0, disabled) set `SO_RCVTIMEO` and `SO_SNDTIMEO` on each accepted connection under `.ASYNC` and `.EPOLL`, before the handler runs. They are best effort: a kernel that rejects one still serves the connection.

---

## CLI Arg Override

`initArgs` and `initFramedArgs` apply `--ip` and `--port` from the process arguments before the port check:

```zig
var server = try zix.Tcp.Server.initArgs(myHandler, .{
    .io = process.io,
    .ip = "127.0.0.1",
    .port = 9300,
    .dispatch_model = .ASYNC,
}, process.minimal.args);
```

- The first argument (the program name) is skipped. Unknown arguments are skipped.
- A missing or bad `--port` value keeps the config value. A repeated flag keeps the last value.
- On Windows and WASI the config is kept as is: the std argument iterator there needs an allocator.

---

## Examples

| File | Dispatch model | Port | Audience |
| :- | :- | :- | :- |
| `examples/tcp_server.zig` | picked per target (`.URING` on Linux, `.ASYNC` elsewhere) | 9043 | per-frame `FrameFn` through `initFramed`, one server for every platform |

A matching `tcp_client` example lands with `zix.Client.Tcp`.

---

## Logger Integration

`ServerConfig.logger: ?*Logger = null`. When set:

- `system(level, "tcp", ...)` for the listening line, setup failures, accept errors, and the per-worker frame count of a `.URING` worker when it stops.
- `conn(peer, dur_ms, err)` after each connection closes under `.ASYNC` and `.EPOLL`. `peer` is the remote address (`"1.2.3.4:54321"`, or `"-"` when it cannot be read). `dur_ms` is the connection duration on the monotonic clock. `err` is null.

Without a logger, the lifecycle lines go to `std.log`.

```zig
var logger = try zix.Logger.init(std.heap.smp_allocator, .{
    .console = .ALWAYS,
});
defer logger.deinit();

var server = try zix.Tcp.Server.init(myHandler, .{
    .io = process.io,
    .ip = "127.0.0.1",
    .port = 9300,
    .dispatch_model = .ASYNC,
    .logger = &logger,
});
```

See `docs/hld-logger-en.md` for the log line format and config details.

---

## Platform Support

- `.ASYNC` runs wherever `std.Io.net.IpAddress` is available.
- `.EPOLL` and `.URING` are Linux only.
- `frameRespond` and `writeAllFD` write the fd with POSIX `write`. Windows support for that path waits on the Windows I/O shim, deferred together with the IOCP and kqueue work.
- `reuseport_cbpf` is reserved: no model reads it, it is kept so existing callers still compile.

---

###### end of hld-tcp
