# HLD: zix.Http2

Pure-Zig HTTP/2 (h2c) server engine: frame codec, HPACK, and a resumable multiplexed state machine on raw fd I/O, no `std.http` in the frame path.

---

## Goals

- Pure-Zig h2c: frame codec plus HPACK (static table, dynamic table, Huffman) with no C FFI and no `std.http` in the frame path.
- One handler per completed stream: the handler receives the `req`/`res`/`ctx` trio (ADR-063), `Response` writing straight to the fd underneath.
- Multiplexed by construction: the `.EPOLL` / `.URING` models drive many connections and many concurrent streams from one worker thread through a resumable state machine, with no thread per stream.
- Router built at comptime, `Server.init` takes a runtime handler (ADR-063), zero heap for routing.
- Raw `std.posix` I/O on the data path: `std.Io` is used only for listen/accept plumbing.
- Native TLS (ALPN h2) additive over the h2c default, so cleartext dispatch is untouched.

---

## Positioning: zix.Http2 vs zix.Http1 vs zix.Grpc

All three are raw-fd engines with the same three dispatch models and (since ADR-063) the same `req`/`res`/`ctx` handler trio. `zix.Http1` and `zix.Grpc` still bake routing into the `Server` type at comptime, `zix.Http2`'s `Server` takes a runtime handler built from a comptime `Router` (see `Server.init` shape below). They differ in protocol and what each `Response` / `Context` exposes for it.

| Aspect | `zix.Http1` | `zix.Http2` | `zix.Grpc` |
| :- | :- | :- | :- |
| Protocol | HTTP/1.1 | HTTP/2 h2c | gRPC over HTTP/2 h2c |
| Handler signature | `fn(*Request, *Response, *Context) anyerror!void` (trio, ADR-062) | `fn(*Request, *Response, *Context) anyerror!void` (trio, ADR-063) | `fn(*Request, *Response, *Context) anyerror!void` (trio, ADR-063) |
| Concurrency per connection | one request at a time (pipelined) | many concurrent streams | many concurrent streams |
| Header codec | raw text parse | HPACK | HPACK |
| Per-request allocator / context | per-request arena via `Context` | per-request stack arena via `Context` | per-request stack arena via `Context` |
| Streaming responses | chunked / SSE helpers | flow-controlled DATA (`sendResponseStreamFD`, raw escape hatch) | `res.sendMessage` |
| Handler error policy | auto-500 when nothing answered | auto-500 when nothing answered | closes an open call with `grpc-status 13` (INTERNAL) |
| `Server.init` shape | `init(handler, config)`, `Router(routes).dispatch` | `init(handler, config)`, `Router(routes).dispatch` | `init(Router(routes), config)` (the one exception: the engine must see `Route.is_server_streaming` before dispatch) |
| Layer relationship | standalone | standalone | builds on `zix.Http2` |

Use `zix.Http2` for browser-grade or prior-knowledge HTTP/2 with raw frame control. Use `zix.Grpc` when the payload is gRPC (it reuses this engine's frame and HPACK layers). Use `zix.Http1` when one request per connection is enough.

---

## Runtime Model

Three dispatch models, selected via `config.dispatch_model` (`DispatchModel` enum). Required: the caller must set it explicitly (no default). `.EPOLL` and `.URING` are Linux-only, and `run()` rejects them off Linux with `Error.ZixHttp2_Server_DispatchModel_NotSupported` (ADR-065).

`run()` checks in this order before it serves: `config.port` (0 returns `ZixHttp2_Server_PortNotConfigured`), the dispatch model, then `public_dir` (`ZixHttp2_Server_PublicDir*`). A rejected config leaves no listener and no static cache behind.

Note: `.EPOLL` and `.URING` bind every worker listener on the calling thread, in worker order, before any worker starts. A bind failure returns from `run()` before anything serves. A worker that cannot start its loop ends the run with `ZixHttp2_Server_EpollSetupFailed` or `ZixHttp2_Server_UringSetupFailed`.

### .ASYNC: Worker Group with Parked Connections

```mermaid
flowchart TD
    PARK["ConnPark (epoll or kqueue)\nlistener + idle connections"] -->|new connection| ACC["worker: accept\nnon-blocking fd, MuxConn.init"]
    ACC -->|wait for the first byte| PARK
    PARK -->|readable| SERVE["any free worker\nbeginCoalesce\nprocess.onReadable(handler, conn)\nendCoalesce"]
    SERVE -->|socket would block| PARK
    SERVE -->|close or error| CLOSE["close the socket"]
```

- `workers` threads (0 = available CPU count) serve connections through the same resumable state machine as `.EPOLL` (`mux/`, one `MuxConn` per connection). An idle connection waits in `ConnPark` and holds no thread.
- A handler runs on its worker, so a slow handler holds that worker and the other streams of its connection until it returns. Set `workers` above the number of slow handlers expected at once.
- A failed accept is logged at WARN and never ends the server. When descriptors or memory run out, the next accept waits 10 ms.
- Canceling `run()` shuts down every open connection (`ConnRegistry.shutdownAll`), also one in the middle of a request, then returns without an error. An idle worker sees the stop within 250 ms.
- The io `async_limit` does not cap it: `workers` does.
- Runs on Linux, macOS, and the BSDs, so it is the model every non-Linux target uses. `ConnPark` has no Windows backend yet.

### .EPOLL: Shared-Nothing Multiplexed Event Loop (Linux only)

```mermaid
flowchart TD
    MAIN["Server.run()"] --> BIND["bind workers SO_REUSEPORT listeners\n(in worker order)"]
    BIND --> SPAWN["spawn workers threads"]
    SPAWN --> W["workerMain\nown listener\nown epoll instance\nown fd slot table (fd -> MuxConn)"]
    W --> WAIT["epoll_wait (drain up to 512 events)"]
    WAIT --> EV{"event fd?"}
    EV -->|listener| ACCEPT["acceptAll\naccept4 NONBLOCK to EAGAIN\nMuxConn.init, register in epoll"]
    EV -->|connection| READ["beginCoalesce\nprocess.onReadable(handler, conn)\nendCoalesce (one write per batch)"]
    ACCEPT --> WAIT
    READ --> WAIT
```

- Each worker owns a private listener, epoll instance, and fd-indexed slot table. The kernel load-balances new connections across the per-worker `SO_REUSEPORT` listeners, so there is no accept thread, no shared queue, and no cross-thread fd handoff.
- One worker drives many non-blocking connections through the resumable h2 state machine in `mux/`, one `MuxConn` per fd, so concurrency is bounded by connection count, not thread count.
- Every frame a readable batch writes (HEADERS plus DATA per stream, times the streams in the batch) coalesces into a single `write()` through a per-worker sink (`beginCoalesce` / `endCoalesce`), instead of one write per frame.
- `workers` is the mux worker count (0 = available CPU count). Each worker pins to one allowed CPU, physical cores first. A handler runs inline on the worker, so it must stay bounded: a long handler blocks that worker's other connections.
- `worker_stack_size_bytes` sets each worker thread stack, `busy_poll_us` sets `SO_BUSY_POLL` on accepted connections, and `reuseport_cbpf` attaches the CPU steering program to the listener group (a kernel that refuses it logs a warning and keeps the default hash).
- When descriptors or memory run out, the worker leaves its listener alone for 10 ms and keeps serving its open connections. Waiting clients stay in the kernel backlog. A WARN line is logged at most once per second per listener. `.URING` does the same.
- Off Linux, `run()` returns `Error.ZixHttp2_Server_DispatchModel_NotSupported` after logging which model was rejected: pick `.ASYNC` there.

### .URING: Shared-Nothing io_uring Event Loop (Linux only)

Same shared-nothing, one-listener-per-worker topology as `.EPOLL`, but completion-based: a multishot accept and one recv per connection are submitted as SQEs and reaped as CQEs (ADR-037 Phase 4). Each recv fills the connection's read accumulator, then `process.processRing` drives the same resumable state machine. The handler still writes its reply straight to the (non-blocking) fd, batched by the same coalescing sink.

`.URING` has no fallback. When a worker cannot build its ring (an old kernel, a seccomp sandbox, or an `RLIMIT_MEMLOCK` cap too low for the ring), the run ends with `Error.ZixHttp2_Server_UringSetupFailed`: pick `.EPOLL` there. Off Linux the model is rejected outright with `Error.ZixHttp2_Server_DispatchModel_NotSupported`.

---

## Source Layout

```mermaid
graph TD
    zix["src/lib.zig\npublic API root"] --> Http2["tcp/http2/Http2.zig\nzix.Http2 namespace"]

    Http2 --> core["serve.zig + upgrade.zig + Stream.zig + stream_*\nblocking h2c loop\nserveConn"]
    Http2 --> handler["handler.zig + cache.zig\nHandlerFn + invokeHandler\nresponse cache"]
    Http2 --> router["router.zig\nRouter + Route"]
    Http2 --> mux["mux/\nresumable MuxConn state machine\nframe loop + flow control + stream pool"]
    Http2 --> shared["send_best_effort.zig + frame_payload.zig + peer_settings.zig\nshared by serve and mux"]
    Http2 --> frame["frame.zig + FrameHeader.zig\nframe constants + header codec"]
    Http2 --> writer["writer.zig\nwriteAllFD + sendResponseFD / sendResponseEncodedFD"]
    Http2 --> reader["reader.zig\nrecvExact + readFrameHeader"]
    Http2 --> control["control.zig\ncontrol-frame senders"]
    Http2 --> hpack["hpack/\nstatic table + Huffman + integer\ndecoder + encoder + respHeaderBlock"]
    Http2 --> config["Config.zig\nServerConfig"]
    Http2 --> types["Request.zig + Response.zig + Context.zig\nhandler trio"]
    Http2 --> server["Server.zig\nServer + config gates + dispatch_model switch"]
    Http2 --> static["static.zig\npublic_dir fallback\nHEADERS + capped DATA frames"]

    server --> dispatch["dispatch/\nasync epoll uring"]
    server --> tls_mux["tls_mux.zig\nmultiplexed per-core TLS terminator"]
    dispatch --> tls_mux

    dispatch --> core
    dispatch --> mux
    dispatch --> coalesce["coalesce.zig + CoalesceSink.zig\nper-worker frame batching"]
    dispatch --> multiplexers["multiplexers/\nslab + reuseport + cpu_affinity"]
    coalesce --> writer
    mux --> writer
    mux --> control
    mux --> hpack
    mux --> handler
    mux --> shared
    core --> shared
    shared --> control
    core --> reader
    core --> writer
    core --> control
    core --> hpack
    core --> handler
    static --> writer
    writer --> frame
    writer --> hpack
    reader --> frame
    control --> writer
    types --> writer
    static --> static_cache["utils/static/StaticCache.zig\nshared open-file cache"]
```

---

## Public API

Access via `const zix = @import("zix");`

| Symbol | Type | Description |
| :- | :- | :- |
| `zix.Http2.Server` | struct | `init(handler, config)`, then `run()` / `deinit()` (ADR-063: `handler` is a runtime `HandlerFn`, not a comptime route table) |
| `zix.Http2.ServerConfig` | struct | Server configuration, `Config.zig` (see ServerConfig section) |
| `zix.Http2.DispatchModel` | enum(u8) | `.ASYNC`(0, portable) `.EPOLL`(1, Linux-only) `.URING`(2, Linux-only) |
| `zix.Http2.HandlerFn` | type | `*const fn(req: *Request, res: *Response, ctx: *Context) anyerror!void` (ADR-063 trio, mirrors Http1/ADR-062) |
| `zix.Http2.Route` | struct | `{ path, handler, kind = .EXACT }` |
| `zix.Http2.RouteKind` | enum(u8) | `.EXACT` `.PREFIX` (no `.PARAM` this pass) |
| `zix.Http2.Router` | fn | `Router(comptime routes) type`, returns a type whose `dispatch` matches `HandlerFn` exactly (usable directly as the `Server.init` handler); unmatched paths get a 404 `text/plain` |
| `zix.Http2.Request` | struct | `{ method, path, query, headers, body }`, zero-copy view over the stream's decoded headers/body, plus `header(name)`, `queryParam(name)`, `queryParams(allocator)`, `pathSegments(allocator)`, and `splitPath(raw_path)`. An allocation failure returns `ZixHttp2_Request_OutOfMemory` |
| `zix.Http2.Response` | struct | Thin builder over `writer.sendResponseFD` / `sendResponseEncodedFD`: `setStatus` / `setContentType` / `send` / `sendJson` / `sendText` / `sendNoContent`, all `Error!void` (writer errors become `ZixHttp2_Response_*`). `sent: bool` guards the auto-500 |
| `zix.Http2.Context` | struct | `init(io, allocator, fd, sid)`, `deadline: ?std.Io.Clock.Timestamp` + `withTimeout` / `setTimeout` / `withDeadline` / `isExpired` / `timedOut` (clock read through `io`, same as Http1), `logger: ?*Logger` (from `ServerConfig.logger`, same as Http1), `public_dir`, `max_frame_size`, and a stack-arena `allocator` (`FixedBufferAllocator`, `CTX_ARENA_BYTES`, no heap call) |
| `zix.Http2.ServeOpts` | struct | Per-connection serve options built from the config |
| `zix.Http2.serveConn` | fn | `serveConn(handler, fd, opts, io)`: direct blocking connection entry point |
| `zix.Http2.Header` | struct | `{ name: []const u8, value: []const u8 }` decoded request header |
| `zix.Http2.sendResponseFD` | fn | `sendResponseFD(fd, sid, status, content_type, body)`: HEADERS plus DATA, END_STREAM on the last frame (immediate, unmetered) |
| `zix.Http2.sendResponseEncodedFD` | fn | `sendResponseFD` plus a `content-encoding` header (serve a precompressed body) |
| `zix.Http2.sendResponseStreamFD` | fn | Flow-controlled send for a large, caller-owned body (paces by WINDOW_UPDATE, body must outlive the stream) |
| `zix.Http2.serveCached` / `sendCachedFD` / `cacheTtl` | fn | Per-worker response cache (ADR-036), opt-in via `response_cache` (`.EPOLL` / `.URING`) |
| `zix.Http2.HpackEncoder` / `HpackDecoder` / `HpackEntry` | type | HPACK codec types |
| `zix.Http2.huffEncode` / `huffDecode` | fn | HPACK Huffman codec |
| `zix.Http2.FrameHeader` + `parseFrameHeader` / `writeFrameHeaderFD` / `encodeFrameHeader` / `readFrameHeader` | type / fn | Frame-header codec for custom framing |
| `zix.Http2.writeAllFD` / `recvExact` | fn | Blocking write-all and exact read on an fd |
| `zix.Http2.sendSettingsFD` / `sendSettingsAckFD` / `sendPingAckFD` / `sendGoawayFD` / `sendRstStreamFD` / `sendWindowUpdateFD` | fn | Control-frame senders |
| `zix.Http2.FRAME_TYPE_*` / `FLAG_*` / `ERR_*` / `SETTINGS_*` | const | RFC 7540 frame, flag, error, and settings constants |
| `zix.Http2.PREFACE` / `HPACK_STATIC` | const | Connection preface string, HPACK static table |
| `zix.Http2.FRAME_HEADER_LEN` / `FRAME_PAYLOAD_SLACK` / `HPACK_ENCODE_SCRATCH` / `MAX_HEADERS` | const | Frame and buffer sizes |
| `zix.Http2.DEFAULT_INITIAL_WINDOW` / `DEFAULT_MAX_FRAME_SIZE` | const | RFC 7540 defaults (65535, 16384). `DEFAULT_WINDOW_SIZE` and `MAX_PAYLOAD` are the old names, kept for callers |

---

## ServerConfig

Key fields (the full table is in [`docs/zix-config-en.md`](zix-config-en.md)):

```zig
// src/zix/tcp/http2/Config.zig, fields at file scope (exported as zix.Http2.ServerConfig)
io:             std.Io,        // listen/accept plumbing only, must outlive the server
ip:             []const u8,
port:           u16,           // must be non-zero
dispatch_model: DispatchModel, // required, no default
kernel_backlog: u31   = 1024,
workers:        usize = 0,     // 0 = cpu_count workers, every model
worker_stack_size_bytes: usize = 1 * 1024 * 1024,
busy_poll_us:   u32   = 0,     // SO_BUSY_POLL spin window (.EPOLL/.URING), 0 = unset
reuseport_cbpf: bool  = false, // steer a connection to the listener on its CPU (.EPOLL/.URING), opt-in
max_streams:    u32   = 128,   // advertised SETTINGS_MAX_CONCURRENT_STREAMS
max_frame_size: u32   = 16384, // advertised SETTINGS_MAX_FRAME_SIZE
max_header_scratch: usize = 4096,       // HPACK decode scratch per connection (mux path)
max_body:       usize = 16384, // max request body buffered per stream (mux path), a body past this sheds the stream with 413
max_recv_buf:   usize = 32 * 1024,      // per-connection read-buffer floor (mux path)
tls_write_buf_initial_bytes: usize = 16 * 1024,
response_cache: bool  = false, // per-worker response cache (ADR-036), every model
handler_timeout_ms: u32 = 0,   // global deadline seeded onto Context.deadline, 0 = no deadline
public_dir:     []const u8 = "",        // static file root, "" disables static serving
public_dir_cache_ttl_ms:      u32 = 0,  // 0 = never cached, the shipped default
public_dir_cache_max_entries: u32 = 256,// static cache slots, one per file plus its siblings
tls:            ?*tlz.Context = null,   // non-null serves h2 over TLS (ALPN h2), else h2c cleartext
logger:         ?*Logger = null,        // lifecycle lines only, see Logging section
```

Note: `workers` is the worker count of every model (0 = cpu count), and oversubscribing it only adds scheduler churn. The mux path (cleartext `.ASYNC`, `.EPOLL`, `.URING`) reads `max_body`, `max_header_scratch`, and `max_recv_buf`. The blocking `zix.Http2.serveConn`, called directly, ignores `max_body` and `max_header_scratch`: it gives each stream fixed buffers (64 KiB body, 4 KiB header scratch, `Stream.zig`). `max_recv_buf` is a floor: the mux read accumulator is sized to the larger of it and one max frame, so a larger floor cuts `read()` and buffer compaction for big frames. `tls` opts into h2 over TLS: when non-null the server serves on a gated TLS path (the cleartext dispatch models are untouched), and for HTTP/2 the context's ALPN should include `.H2`. The `response_cache` and `cache_*` fields configure the opt-in per-worker cache (ADR-036), read at runtime under `.ASYNC`, `.EPOLL`, and `.URING`.

`handler_timeout_ms` (ADR-063) is the global deadline: seeded onto `Context.deadline` at dispatch, 0 leaves no deadline. A handler may tighten or clear its own via `ctx.setTimeout` / `withDeadline`, checked with `ctx.isExpired()` between steps (the engine never interrupts a running handler, this is opt-in).

---

## Handler Model

```zig
fn home(req: *zix.Http2.Request, res: *zix.Http2.Response, ctx: *zix.Http2.Context) !void {
    _ = req;
    _ = ctx;

    try res.sendText("hello");
}

const router = zix.Http2.Router(&[_]zix.Http2.Route{
    .{ .path = "/", .handler = home },
});

var server = zix.Http2.Server.init(
    router.dispatch,
    .{ .io = process.io, .ip = "0.0.0.0", .port = 8082, .dispatch_model = .EPOLL },
);
defer server.deinit();
try server.run();
```

- `Server.init` takes a runtime `handler: HandlerFn` (ADR-063), built via `Router(&[_]Route{...}).dispatch`. Routes themselves stay comptime (baked into the router type), but the server no longer bakes the route table into its own type, so `Server` is one concrete struct, not a generic.
- The handler is called once per completed stream (END_HEADERS plus END_STREAM), via `handler.invokeHandler` which builds the trio and dispatches. `req.method`, `req.headers`, and `req.body` all point into per-stream buffers and are valid only for the duration of the call.
- `ctx.allocator` is a per-request stack arena (`FixedBufferAllocator`, no heap call), `ctx.io` carries the connection's `std.Io`, and `ctx.deadline` / `isExpired()` cover Layer B timeouts (see `handler_timeout_ms` above).
- The handler returns `anyerror!void`. On error, `invokeHandler` auto-completes one 500 (`writer.sendResponseFD(fd, sid, 500, "text/plain", "Internal Server Error")`), but only when nothing was written yet (neither `res.sent` nor `writer.respondedFD()`), so a partially sent response is never corrupted.
- Responses go out through `Response.send` / `sendJson` / `sendText` / `sendNoContent`, thin builders over the same `writer.sendResponseFD` / `sendResponseEncodedFD` writers as before (byte-identical wire, ADR-063 changed only what wraps the call). A large, process-lifetime body still uses the raw `sendResponseStreamFD` escape hatch (`mux/send_stream.zig`) directly (paced by flow control), not wrapped by `Response`.
- The engine resolves the path to a handler through `Router(routes).dispatch` before the call (EXACT then longest-PREFIX match, unmatched paths try the static fallback below and then get 404 `text/plain`), so the handler does not parse or match the path itself.

---

## Static File Serving

`public_dir` (ADR-064) serves an unmatched route as a file before the 404. Empty (the default) disables it, and a missing directory fails at `run()` with `error.ZixPublicDirNotFound` rather than 404-ing every file request at runtime.

```mermaid
flowchart TD
    A["router: no route matched"] --> B{"ctx.public_dir set?"}
    B -->|no| Z["404 Not Found"]
    B -->|yes| C{"unsafe path?\n'..', absolute, root '/', past PUBLIC_PATH_MAX"}
    C -->|yes| Z
    C -->|no| D["negotiate encoding, resolve the file"]
    D -->|absent or a directory| Z
    D -->|found| E{"Range header?"}
    E -->|none or malformed| F["200, whole file"]
    E -->|satisfiable| G["206 with Content-Range"]
    E -->|past the end| H["416, headers only"]
    F --> I["one HEADERS frame, then DATA frames"]
    G --> I
    I --> J["last DATA frame carries END_STREAM"]
```

- One HEADERS frame carries the status, content type, `content-length`, `accept-ranges`, and `content-range` when the response is a 206. An empty file closes the stream on HEADERS with no DATA at all.
- DATA frames are capped at the **peer's** `SETTINGS_MAX_FRAME_SIZE`, not at this server's `max_frame_size`. The two are different values: `max_frame_size` is what this server advertises it will accept, and sizing outbound frames by it is what a conforming peer answers with `FRAME_SIZE_ERROR`. The peer value arrives from the mux, from SETTINGS frames mid-connection, or from the base64 `HTTP2-Settings` header on an h2c upgrade.
- A 206 whose HEADERS block does not fit the encode scratch falls back to the whole file as 200. When even the 200 block does not fit, the stream is closed with RST_STREAM `INTERNAL_ERROR`.
- Range (RFC 7233) is served: 206 for a satisfiable range, 416 with `Content-Range: bytes */length` for a well-formed range past the end, and a malformed header is ignored so the whole file is sent, which is what section 3.1 asks for. A multi-range header answers the first range only.
- Both the cached and uncached paths are built, so `public_dir` behaves the same whether or not `public_dir_cache_ttl_ms` is set. With it set, a repeat request costs a hash lookup instead of an open plus a stat, and `.br` / `.gz` siblings are resolved once at insert instead of probed per request. The HTTP/2 response does not carry `Vary: Accept-Encoding`, cached or not.
- Zero copy (`sendfile`) is used on Linux while frames go straight to the socket. While the `.EPOLL` / `.URING` batching hook is set, zero copy is refused, or the body would overtake frames already staged. The body is then cut from a resident snapshot instead.
- Static sends use the same unmetered `writer` frame writes `Response.send` uses, not the window-paced `sendResponseStreamFD`. That is consistent with the rest of the engine and is worth revisiting alongside that path rather than separately.
- `public_dir_upload` is not offered here. `zix.Http2` has no upload handler convention, unlike `zix.Http1`.

---

## Multiplexed State Machine

The `.EPOLL` / `.URING` models drive `mux/` (`process.onReadable` or `process.processRing`, then `frame_loop.run`), one `MuxConn` per fd. The read accumulator (`rbuf`, tracked by `rstart` / `rend`) persists across readable events and holds a partial frame until the rest arrives, so a worker can resume a connection mid-frame and drive many connections from one thread.

A connection advances through preface phases, then a frame loop:

```mermaid
stateDiagram-v2
    [*] --> await_preface
    await_preface --> h2: PRI preface + server SETTINGS
    await_preface --> await_upgrade: HTTP/1.1 Upgrade
    await_upgrade --> await_preface2: 101 written
    await_preface2 --> h2: preface + server SETTINGS
    h2 --> h2: frame loop
```

Inside the `.h2` phase the frame loop reads a 9-byte header, waits for the full payload to arrive in `rbuf` (returning `keep_alive` when it has not), then dispatches by type:

- SETTINGS: apply the peer's header-table size and initial window (adjusting every open stream's send window per RFC 7540 6.9.2), then ACK and grant a connection-level WINDOW_UPDATE.
- HEADERS / CONTINUATION: claim a stream slot, HPACK-decode the block into the stream's headers, and dispatch when END_HEADERS plus END_STREAM are seen.
- DATA: return WINDOW_UPDATE for the connection and stream, copy the payload into the stream body, and dispatch on END_STREAM. A body past `max_body` sheds the stream with a 413 and END_STREAM instead of truncating, crediting only the connection window for the discarded bytes.
- WINDOW_UPDATE: grow the connection or stream send window and resume any parked response body.
- RST_STREAM: release the stream slot. PING: reply with an ACK. GOAWAY: close the connection.

A protocol violation (stream id 0 where illegal, an oversize frame, a bad preface) sends GOAWAY or RST_STREAM. The blocking `serve.serveLoop` runs the same protocol over blocking reads with a per-connection stream array instead of the pooled slots. Both paths share the best-effort senders (`send_best_effort.zig`), the padding strip (`frame_payload.zig`), and the SETTINGS exchange (`peer_settings.zig`).

---

## HPACK

`hpack/` is a full HPACK codec with no external dependency, one file per concern (tables, Huffman, prefix integers, dynamic table, decoder, encoder, response block).

- Request decoder: the 61-entry static table plus a dynamic table (up to 128 entries) backed by a connection-lifetime buffer (`DynamicTable.buf`, 8 KB) with size-bounded eviction and in-place compaction. Indexed and literal values are copied into the caller's per-stream scratch, so decoded header slices stay stable even after the scratch is reused for the next stream. Huffman-coded strings are decoded on the fly.
- Response encoder: stateless (static table plus literal-without-indexing, never the dynamic table or a size update), so a given header block is byte-identical on every connection.
- `respHeaderBlock`: encodes `[:status, content-type, content-encoding, content-length]`. Because the encoder is stateless, the `[:status, content-type, content-encoding]` prefix is cached per distinct triple (an append-only, lock-free-read cache) and only the varying `content-length` is re-encoded per call, so a hot response path skips the repeated static-table scans and the Huffman encode of the same content-type.

---

## Flow Control

Send-side flow control follows RFC 7540 6.9. Each `MuxConn` carries a connection-level send window, and each open stream carries its own send window, both starting at 65535 (adjusted by the peer's advertised initial window).

- `pumpBody` (`mux/flow.zig`) sends DATA capped by `min(connection window, stream window, peer max frame size)`. What does not fit is parked on the stream (`pending_body`, `pending_end`) and the stream slot stays borrowed. END_STREAM rides the final frame only once the whole body has gone out.
- A WINDOW_UPDATE resumes parked work: `resumeStream` for a stream-level grant, `resumeAll` for a connection-level grant. The slot is freed once its body fully drains.
- `sendResponseStreamFD(fd, sid, status, content_type, content_encoding, body)` is the public entry. The body is referenced, not copied, so it must outlive the stream (a process-lifetime cache, not a per-request scratch buffer). With no active connection context (the blocking non-mux serve paths) it falls back to an immediate, unmetered send. A response header block that does not fit resets the stream with `INTERNAL_ERROR` and sends no DATA.
- Inbound DATA returns a WINDOW_UPDATE for both the connection and the stream so the peer keeps sending.

---

## h2 over TLS

Setting `config.tls` (a `*tlz.Context`) opts into HTTP/2 over TLS (TLS 1.3 with a 1.2 fallback, ALPN h2). The `Server.zig` `run()` switch picks the serve path by `dispatch_model`. Every path takes TLS 1.3 and the 1.2 fallback:

- `.EPOLL` / `.URING`: `tls_mux.runTlsMux`. One `SO_REUSEPORT` epoll worker per core terminates TLS in place via a resumable session (`tcp/tls/tls_session.zig`) and multiplexes many connections per worker, with no socketpair and no thread per connection. The resumable h2 mux consumes the decrypted plaintext, and its reply frames are encrypted back into TLS records through the thread-local frame write hook. Outbound ciphertext that does not fit is staged per connection and flushed on the next EPOLLOUT, so a slow client never parks the worker.
- `.ASYNC`: `dispatch/async.zig` `runTls`. The same fixed workers and `ConnPark` as cleartext serve the TLS connections with the session and mux code of `tls_mux.zig`. An idle connection holds no thread. An answer a slow client does not take is staged up to 256 KiB, and the connection is parked until the socket takes more. Past 256 KiB the handler waits for the client. A failed accept is logged at WARN and never ends the listener.

The write hook (`writer.write_hook`) is the shared mechanism: the mux writes plaintext through `writer.writeAllFD`, and the hook seals it into records on the TLS path (the same hook batches frames into one write per readable batch on the cleartext `.EPOLL` / `.URING` path). The cleartext hook is installed by `coalesce.zig`, `mux/` only writes through `writer`. The cert / key / policy live in the `tlz.Context` (ADR-047), reused across engines. TLS runs on its own performance band. See [`src/tlz/docs/hld-en.md`](../src/tlz/docs/hld-en.md).

---

## Logging

`config.logger` receives server lifecycle lines only (listening notices, a refused `reuseport_cbpf`) via `logger.system()`. When null, lifecycle lines print to stderr only in Debug builds and are silent in release builds.

Per-stream access logging is the engine's, not the handler's. When `config.logger` is set the engine writes one `[http2:access]` record after every served stream, taking the status and byte count off the `Response`. A handler that frames its own bytes through `writer.sendResponseFD` is still recorded, but its byte count reads 0, so such a handler may call `logger.access()` itself where the real size is known. A file served by the static fallback is recorded the same way, with a byte count of 0.

---

## Memory Model

| Scope | Storage | Lifetime |
| :- | :- | :- |
| Route table | comptime (zero heap cost) | Process |
| Frame payload + stream array (`serveConn`) | `smp_allocator`: one payload buffer plus `max_streams` inline `Stream` slots (each carries its own body and header-scratch buffers) | Connection |
| Per-connection MuxConn (mux path) | `smp_allocator`: read accumulator (`max_recv_buf` floor) plus a `max_streams`-wide `*MuxStream` pointer array and slot flags | Connection |
| Open stream state (mux path) | per-worker thread-local `MuxStream` pool (free-list), each slot's `max_body` and `max_header_scratch` buffers reused across borrows | Concurrent stream (returned to the pool on close) |
| HPACK dynamic table | inline in the connection's decoder (`DynamicTable.buf`, 8 KB) | Connection |
| Per-worker response cache (opt-in) | `smp_allocator`, `cache_max_entries` * `cache_max_value_bytes` per worker | Worker thread |
| Handler allocations | `ctx.allocator`: a stack `FixedBufferAllocator` (`CTX_ARENA_BYTES`, no heap call), reset per request | Request |
| Static file cache (opt-in) | one demand-paged mapping shared by every worker and every HTTP engine in the process, `public_dir_cache_max_entries` slots holding an open file, its size, and its prerendered header | Process |

The mux (cleartext `.ASYNC`, `.EPOLL`, `.URING`) borrows each stream slot from a per-worker thread-local pool (a free-list of `MuxStream`), so resident stream memory tracks the number of concurrent streams on that worker, not connections times `max_streams`. An idle connection holds only its `max_streams`-wide pointer array and its read buffer, not `max_streams` full stream buffers. A closed stream returns its slot (buffers retained) to the pool for the next borrow, so the steady state does no per-stream allocation. The blocking `serveConn` path instead reserves a per-connection inline `Stream` array up front.

---

## Known Limits

| Limit | Behaviour |
| :- | :- |
| Request body per stream | Mux path: buffered up to `max_body` (16 KB default). `serveConn`: a fixed 64 KiB per stream (`Stream.BODY_BUF_SIZE`). A body past the buffer cap sheds the stream with a 413 and END_STREAM, so the handler never sees a truncated slice and a corrupt body never dispatches. Only the connection window is credited for the discarded bytes, keeping the connection usable for its other streams |
| Concurrent streams | Advertised as `max_streams` (`SETTINGS_MAX_CONCURRENT_STREAMS`). A stream opened beyond it is answered with `REFUSED_STREAM`, so the advertised value must be at least the peer's concurrent-stream count |
| h2c upgrade | Served on the mux path: `101`, then the connection preface and server SETTINGS, then the request carried on stream 1 (`:method`, `:path`, `:scheme`, no body, same as the blocking `serveConn` path). A request line past `max_header_scratch` gets `400` |
| Header block scratch | Mux path: `max_header_scratch` per connection (4 KB default). `serveConn`: a fixed 4 KiB per stream (`Stream.HEADER_SCRATCH_SIZE`). A header set that overflows it is answered with `COMPRESSION_ERROR` and RST_STREAM |
| Frame size | A frame larger than `max_frame_size` plus slack is a `FRAME_SIZE_ERROR` and closes the connection with GOAWAY. Outbound DATA is sized by the peer's advertised value instead, never by this one |
| Static files | `public_dir` serves whole files and single ranges. A multi-range header answers the first range only, and there is no `public_dir_upload` companion on this engine |
| TLS | h2 over TLS (TLS 1.3 + 1.2, ALPN h2), opt-in via `config.tls`, on its own perf band. `.EPOLL` / `.URING` terminate in an event-driven epoll-mux worker, `.ASYNC` per connection in a worker thread. See [`src/tlz/docs/hld-en.md`](../src/tlz/docs/hld-en.md) |

Endpoints that need a large request body should read it in DATA frames within `max_body`, or move the bulk transfer to a streaming design (the buffered model covers bounded bodies).

For implementation details see [`docs/lld-http2-en.md`](lld-http2-en.md). For the TLS terminator see [`src/tlz/docs/hld-en.md`](../src/tlz/docs/hld-en.md).

---

###### end of hld-http2
