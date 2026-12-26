# HLD: zix.Http3

Pure-Zig HTTP/3 (RFC 9114) server over QUIC (RFC 9000 / 9001 / 9002), built on the `zix.Udp` datagram substrate (`src/zix/udp/datagram/`). TLS 1.3 is mandatory: QUIC has no cleartext mode. Packet protection and key derivation use `std.crypto`, the TLS 1.3 messages and key schedule come from the `tlz` package.

There is no HTTP/3 client in zix.

---

## Status

Server implemented on zix 0.6.x under `.ASYNC`, `.EPOLL`, and `.URING`. No HTTP/3 client. See ADR-049 and ADR-050 for the original design rationale.

---

## Goals

- One coherent engine family: the same comptime `Router`, the same `DispatchModel` enum, and the same `tlz.Context` as `zix.Http1` / `zix.Http2`.
- Pure-Zig from the RFCs: the QUIC transport, packet protection, TLS 1.3 handshake glue, and QPACK header compression are all written from the specifications and proven byte-exact against the RFC worked examples in-file.
- The server is the product, the primitives are exposed: the low-level QUIC / TLS / QPACK building blocks are public so a peer (a test harness, a future client) can build the other side of the wire, mirroring how `zix.Http2` exposes its frame / HPACK primitives.
- Explicit over implicit: every behavior named in config, `dispatch_model` required with no default.
- `.ASYNC` on every platform, `.EPOLL` and `.URING` on Linux. `run()` rejects a model the target cannot run with `ZixHttp3_Server_DispatchModelUnsupported`, before anything binds.
- `io: std.Io` is a config field, so `run()` takes no argument.
- Separation of concern: `src/zix/udp/http3/` sits on `src/zix/udp/datagram/` (the raw datagram socket and batches) and reuses `tlz` for the TLS 1.3 message builders and key schedule.

---

## Runtime Model

### Handshake (the server send path)

QUIC carries the TLS 1.3 handshake inside CRYPTO frames, not TLS records: QUIC packet protection replaces TLS record protection (RFC 9001 section 4).

```mermaid
flowchart TD
    A["client Initial packet\n(long header, DCID)"] --> B["derive Initial keys\nfrom DCID (RFC 9001 5.2)"]
    B --> C["remove header protection\n+ AEAD-decrypt (AES-128-GCM)"]
    C --> D["reassemble CRYPTO stream\n-> ClientHello"]
    D --> E["ServerHello Initial\n(X25519 ECDHE, negotiate cipher)"]
    E --> F["derive Handshake keys\n(quic/keyschedule.zig)"]
    F --> G["Handshake flight (CRYPTO):\nEE + Certificate + CertVerify + Finished"]
    G --> H["derive 1-RTT application keys"]
    H --> I["1-RTT ready:\nHANDSHAKE_DONE + SETTINGS"]
```

### Request / response (1-RTT)

```mermaid
flowchart TD
    A["short-header 1-RTT packet"] --> B["decrypt with app keys,\nreconstruct packet number (A.3)"]
    B --> C["record packet number\n(AckTracker)"]
    C --> D["parse client bidi STREAM frames\n(id & 0x03 == 0)"]
    D --> E["QPACK-decode HEADERS\n-> :method, :path"]
    E --> F["Huffman-decode :path if flagged"]
    F --> G["Router.dispatch(req, res, ctx)\nor bare handler"]
    G --> H["handler fills res.status / res.body"]
    H --> I{"body fits one packet?"}
    I -->|yes| J["coalesce ACK + HANDSHAKE_DONE +\nSETTINGS + MAX_STREAMS + MAX_DATA +\nresponse into one sealed 1-RTT packet"]
    I -->|no| K["register SendStream,\npump across many packets\n(congestion-window bounded)"]
```

---

## Source Layout

```
src/zix/udp/http3
|
|___/dispatch
|   |___UringTx.zig          (double-buffered send batch of one ring worker)
|   |___WorkerCtx.zig        (config, socket, index, and stop flags of one epoll or uring worker)
|   |___WorkerState.zig      (connection table and pools of one worker)
|   |___async.zig            (.ASYNC: one worker on the calling thread, every platform)
|   |___epoll.zig            (.EPOLL: per-core SO_REUSEPORT workers, Linux)
|   |___uring.zig            (.URING: per-core io_uring workers, Linux)
|
|___/h3                      (HTTP/3 layer, RFC 9114)
|   |___/qpack               (QPACK, RFC 9204, and the Huffman codec)
|   |___/reassembly          (requests held until their stream ends)
|   |___h3.zig               (frame types, control stream, message rules)
|   |___request.zig          (request stream decoding)
|   |___response.zig         (response framing)
|
|___/quic                    (QUIC transport, RFC 9000, 9001, 9002)
|   |___Connection.zig       (per-connection state)
|   |___crypto.zig           (Initial secrets, AEAD keys, header protection)
|   |___demux.zig            (connection ID table)
|   |___flight.zig           (server Handshake flight)
|   |___keyschedule.zig      (handshake and 1-RTT keys)
|   |___packet.zig           (long and short headers, packet numbers)
|   |___protection.zig       (open and seal packets)
|   |___quic_tls.zig         (CRYPTO reassembly, key usage, 0-RTT policy)
|   |___recovery.zig         (RTT, loss detection, NewReno)
|   |___serverhello.zig      (ServerHello Initial)
|   |___... and the other transport files (varint, frame, flow, close, stream, transport_params)
|
|___/serve                   (one datagram through the engine, every model)
|   |___event.zig            (Event: the outcome of one datagram)
|   |___handshake.zig        (ServerHello and Handshake flight step)
|   |___maintenance.zig      (ACKs, stream credit, PTO resend, idle sweep)
|   |___pump.zig             (multi-packet send of a large body)
|   |___ready.zig            (Ready: a request served now, held, or refused)
|   |___respond.zig          (request to handler to response)
|   |___serve.zig            (processDatagram, serveDatagram)
|
|___Config.zig               (server config, exported as ServerConfig)
|___Context.zig              (stream ID, deadline helpers, handler arena)
|___Http3.zig                (namespace: zix.Http3)
|___PathParam.zig            (one captured :param)
|___Request.zig              (decoded request)
|___Response.zig             (the response a handler fills)
|___Server.zig               (Server: init, model gate, run)
|___clock.zig                (wallClockNs, nowUs)
|___content_encoding.zig     (ContentEncoding enum)
|___handler.zig              (HandlerFn, invokeHandler)
|___log.zig                  (lifecycle lines and the access record)
|___router.zig               (Router, Route, RouteKind, pathParam)
|___static.zig               (public_dir fallback with the cache pin)
```

Every record or enum split out of a primitive namespace file sits next to it (`quic/LongHeader.zig` next to `quic/packet.zig`), and the namespace file re-exports it, so `zix.Http3.packet.LongHeader` still resolves. The full file list is in [`docs/lld-http3-en.md`](lld-http3-en.md).

Export from `src/zix/lib.zig`:

```zig
pub const Http3 = @import("udp/http3/Http3.zig");
```

---

## Public API

Access via `const zix = @import("zix");`

| Symbol | Type | Description |
| :- | :- | :- |
| `zix.Http3.Server` | struct | `init(handler, config)`, then `run()` and `deinit()`. Fields: `config`, `handler` |
| `zix.Http3.HandlerFn` | fn type | `*const fn (req: *const Request, res: *Response, ctx: *Context) anyerror!void` |
| `zix.Http3.Request` | struct | Decoded request: `method`, `path`, `authority`, `body`, `body_received`, `body_complete`, `accept_encoding`, plus `bodyReceived()` / `bodyComplete()` |
| `zix.Http3.Response` | struct | Handler-filled response: `status`, `body`, `content_type`, `content_encoding`, `sent`, plus `setStatus`, `send`, `setContentEncoding` |
| `zix.Http3.Context` | struct | Per-request context: `stream_id` (QUIC has no per-request fd), `deadline_ns`, `io`, `allocator` (a 4 KiB stack arena, `Context.ARENA_BYTES`), `public_dir`, `static_slot`. Methods: `withTimeout`, `setTimeout`, `withDeadline`, `isExpired`, `timedOut` |
| `zix.Http3.ContentEncoding` | enum | `identity` / `gzip` / `br`, the coding the handler selected for `res.body` |
| `zix.Http3.ServerConfig` | struct | The `Config.zig` record, see ServerConfig below |
| `zix.Http3.DispatchModel` | enum(u8) | The shared model enum: `ASYNC=0`, `EPOLL=1`, `URING=2`, `IOCP=3`, `KQUEUE=4`. HTTP/3 runs `ASYNC`, `EPOLL`, and `URING` |
| `zix.Http3.Router(routes)` | generic fn | Comptime route table, mirrors `zix.Http1` / `zix.Http2` |
| `zix.Http3.Route` | struct | `path`, `handler`, `kind` (`EXACT` / `PARAM` / `PREFIX`) |
| `zix.Http3.pathParam(name)` | fn | Look up a `:name` segment captured by a PARAM route |

Low-level primitive namespaces, exposed so a peer can build the other side of the wire: `crypto`, `protection`, `keyschedule`, `qpack`, `huffman`, `packet`, `varint`, `frame`, `quic_tls`, `serverhello`, `flight`, `transport_params`, `h3`, `flow`, `close`, `recovery`, `demux`, `stream`, `request`, `reassembly`, `response`, plus `tls_key_schedule` and `tls_handshake` (the `tlz.key_schedule` and `tlz.handshake` modules). Function and type names are unchanged from zix 0.5.x. Value constants now use SCREAM_CASE, error sets follow Error Handling below, and the signature changes are listed in the changelog.

### Server methods

| Method | Description |
| :- | :- |
| `init(handler, config)` | Stores the handler and the config. No validation, no error. |
| `run()` | Validates first (`ZixHttp3_Server_PortNotConfigured` on a zero port, `ZixHttp3_Server_TlsRequired` on a null TLS context, `ZixHttp3_Server_DispatchModelUnsupported` for a model the target cannot run, `ZixHttp3_Server_PublicDir*` for a `public_dir` it cannot enter), installs the static cache when `public_dir` is set, then binds and serves on the model in `config.dispatch_model`. Blocks until the workers stop. |
| `deinit()` | No-op. `run()` releases every worker resource when it returns. |

---

## ServerConfig

```zig
// Config.zig, exported as zix.Http3.ServerConfig
io: std.Io,                             // caller-owned, must outlive the server
allocator: std.mem.Allocator,           // general-purpose (e.g. std.heap.smp_allocator)
ip: []const u8,                         // bind address
port: u16,                              // bind port, must be non-zero
dispatch_model: DispatchModel,          // required, no default (ADR-050)
workers: usize = 0,                     // .EPOLL and .URING: 0 = one worker per CPU
worker_stack_size_bytes: usize = 512 * 1024, // .EPOLL and .URING worker thread stack
busy_poll_us: u32 = 0,                  // SO_BUSY_POLL spin window (0 = unset)
reuseport_cbpf: bool = false,           // steer by receiving CPU, keep false for QUIC
recv_batch: usize = 32,                 // datagrams per recvmmsg call
send_batch: usize = 32,                 // packets coalesced per sendmmsg flush
max_recv_buf: usize = 1500,             // receive buffer per datagram, common Ethernet MTU
socket_rcvbuf: usize = 4 * 1024 * 1024, // requested SO_RCVBUF (kernel clamps)
socket_sndbuf: usize = 4 * 1024 * 1024, // requested SO_SNDBUF (kernel clamps)
gso_enabled: bool = true,               // UDP GSO on send, probed at worker start
cid_len: u8 = 8,                        // server-issued connection ID length (RFC 9000 5.1)
max_idle_ms: u32 = 30000,               // idle timeout (RFC 9000 10.1)
max_streams: u32 = 128,                 // concurrent request streams (RFC 9000 4.6)
max_datagram_size: u64 = 1200,          // 1-RTT datagram target (clamped by peer + 16 KiB)
max_stream_chunk: usize = 0,            // STREAM payload cap per packet, 0 = derive
max_inflight_packets: usize = 128,      // congestion-window ceiling and loss ring depth
initial_window_packets: usize = 32,     // initial congestion window in packets
max_pending_request_streams: usize = 16, // requests one worker assembles at once
max_request_stream_bytes: usize = 8192, // largest request a handler can be given whole
tls: ?*tlz.Context = null,              // TLS 1.3 context, required, null rejected at run
logger: ?*Logger = null,                // lifecycle lines and access records when set
handler_timeout_ms: u32 = 0,            // seeds Context.deadline_ns, 0 = no deadline
public_dir: []const u8 = "",            // static file root, "" disables static serving
public_dir_cache_ttl_ms: u32 = 0,       // 0 also disables static serving here
public_dir_cache_max_entries: u32 = 256, // static cache slots
```

`io`, `allocator`, `ip`, `port`, and `dispatch_model` are required (no defaults). `tls` defaults to `null` but is rejected at `run()`: a QUIC server must present a TLS 1.3 certificate. `DispatchModel` is the shared model enum (`src/zix/shared/dispatch.zig`), not defined here. Field details per dispatch model are in [`docs/zix-config-en.md`](zix-config-en.md).

`reuseport_cbpf` (ADR-061) stays available but keep it `false`: per-packet CPU steering breaks QUIC flow affinity (a connection's packets land on workers without its state), measured as a heavy throughput drop with zero failed requests. The TCP engines are the value case for this field, not `zix.Http3`.

---

## Router / Route

The router is the same shape as `zix.Http1` / `zix.Http2`: a comptime table dispatched on the decoded request path.

```zig
const Routes = zix.Http3.Router(&[_]zix.Http3.Route{
    .{
        .path = "/",
        .handler = home,
    },
    .{
        .path = "/users/:id",
        .handler = user,
        .kind = .PARAM,
    },
    .{
        .path = "/static",
        .handler = files,
        .kind = .PREFIX,
    },
});

var server = zix.Http3.Server.init(Routes.dispatch, config);
```

| Kind | Match | Lookup |
| :- | :- | :- |
| `EXACT` (default) | Whole path equals the route | `std.StaticStringMap`, O(1) |
| `PARAM` | `:name` segments capture, other segments must match | first registered match wins, read with `pathParam("name")` |
| `PREFIX` | Longest registered prefix on a `/` boundary | longest match wins |

The query string is stripped before matching (matching sees the path up to `?`), the handler still receives the full path. The path param store is sized at compile time to the PARAM route with the most `:params`. An unmatched path tries the static fallback below, then returns `404 Not Found`. `Routes.dispatch` is itself a `HandlerFn`, so it plugs straight into `Server.init`. A single bare handler works too (no router).

---

## Static File Serving

`public_dir` (ADR-064) serves an unmatched route as a file before the 404, with `..` rejected. `run()` checks the directory first and returns `ZixHttp3_Server_PublicDirNotFound`, `ZixHttp3_Server_PublicDirNotADirectory`, or `ZixHttp3_Server_PublicDirUnreadable` when it cannot be entered.

**This engine differs from the other two, and the difference is not an optimization.** On `zix.Http1` and `zix.Http2` the response is written inside the handler call, so a body can come from a descriptor that is only open for that call. Here it cannot: `Response` is a value holder, and a body too large for one packet is parked in a send-stream slot, fragmented by the pump across many packets, held until every range is acknowledged, and rewound and re-sent on loss or on a probe timeout. The body has to be stable, randomly readable memory that outlives the handler.

So the body comes from a snapshot the cache holds, and the cache pin is held for the whole response rather than for the handler call. The cache is the process-wide `utils/static` cache (`StaticCacheRegistry`), shared with the other HTTP engines in the process. Two consequences follow:

- **`public_dir_cache_ttl_ms = 0` disables static serving entirely on this engine**, not merely the cache, because there is no other safe body source. `run()` logs a WARN line when `public_dir` is set without it, and the router falls through to 404.
- A file larger than `SNAPSHOT_MAX_BYTES` (8 MiB) is not served, and a full cache table serves no file rather than an unsafe one.

```mermaid
flowchart TD
    A["router: no route matched"] --> B{"ctx.public_dir set?"}
    B -->|no| Z["404 Not Found"]
    B -->|yes| C{"cache installed?"}
    C -->|no, ttl is 0| Z
    C -->|yes| D["resolve, negotiate, pin the slot"]
    D -->|miss| Z
    D -->|hit| E["res.send(snapshot), ctx.static_slot = slot"]
    E --> F{"response fits one packet?"}
    F -->|yes| G["body already copied, release the pin now"]
    F -->|no| H["park in a send-stream slot, keep the pin"]
    H --> I["pump reads the snapshot per packet and per retransmit"]
    I --> J["release on ack-complete, on idle, or when the worker stops"]
```

The pin is released where a body's life ends: when the last range is acknowledged (`Connection.onAckFrame`), when the connection goes idle (`serve/maintenance.zig`), and when a worker stops (it hands back every pin its connections still hold). Missing one would pin a cache entry for the life of the process.

The server that installed the cache shuts it down when `run()` returns. A server that found a cache already installed leaves it to its owner.

A **file mapping was built and then rejected here.** Rewriting a file in place, which is what copying a new build over a served file does, changes the bytes under a mapping a response is still reading, and a file that shrank faults past its own end and takes the process with it. An atomic rename is safe, an in-place rewrite is not, and a server that can be crashed by copying a file into its own `public_dir` is not an acceptable trade. A snapshot cannot be changed underneath a response. See ADR-064 for the measurements.

Range (RFC 7233) is not served on this engine: a static response is always the whole file with a 200.

---

## Request / Response

```zig
// Request.zig
method: []const u8,
path: []const u8,
authority: []const u8 = "",
body: []const u8 = "",
body_received: u64 = 0,
body_complete: bool = true,
accept_encoding: []const u8 = "",

pub fn bodyReceived(self: Self) u64
pub fn bodyComplete(self: Self) bool

// Response.zig
status: u16 = 200,
body: []const u8 = "",
content_type: []const u8 = "text/plain",
content_encoding: ContentEncoding = .identity,
sent: bool = false,

pub fn setStatus(self: *Self, status: u16) void
pub fn send(self: *Self, body: []const u8) void            // stores the body, sets sent
pub fn setContentEncoding(self: *Self, encoding: ContentEncoding) void
```

The request slices point into the engine's per-connection decode buffer and are valid only for the duration of the handler call. On the serve path `method`, `path`, `accept_encoding`, and `body` are populated from the wire (`authority` keeps its default). `body` carries the request body, `bodyReceived()` counts the body bytes that arrived, and `bodyComplete()` says whether the handler is holding all of them.

A request with a body rarely arrives in one packet (a client commonly writes its HEADERS frame and its DATA frame separately), so the engine holds such a request until the client ends its stream and runs the handler once, with the whole body: see `h3/reassembly/` in the LLD. `max_request_stream_bytes` is how large that body may be, so a deployment that accepts big uploads sizes it rather than living with a built-in limit. Past it the body is delivered cut, counted honestly, and reported false, never as a fragment that reads whole. When every one of the worker's `max_pending_request_streams` slots is busy with a request still arriving, a new one is answered 503: no handler is ever run against a body the engine knows it is missing.

The response body is copied into the send path after the handler returns, so it may point at handler-owned or static memory (see the example's threadlocal scratch and process-lifetime `big_body`). `content_type` is part of the handler API but the response path QPACK-encodes only `:status` and, when the handler set one, `content-encoding`.

### Handler error policy

The handler returns `anyerror!void`. `handler.invokeHandler` completes a handler error as one auto-500, but only when the handler wrote nothing yet (`Response.sent`), so an intentionally sent response is never overwritten:

| Condition | What the engine does |
| :- | :- |
| error returned and `!res.sent` | Sets `res.status = 500` and clears `res.body`, then the normal send path carries it |
| error returned after `res.send(...)` | Nothing, the response the handler built is sent as it stands |

The completion here is a struct fill, not a socket write, which is what separates this engine from the TCP engines:

- The auto-500 body is empty. `zix.Http1` and `zix.Http2` write a `text/plain` body reading `Internal Server Error`, this engine sends the status alone.
- There is no failed-send case. `res.send` only fills the struct and returns `void`, so a handler cannot fail to send the way `try res.send(...)` can on a TCP engine, and every error that reaches `invokeHandler` is decided purely by `res.sent`.

One other `500` comes from the engine itself rather than from a handler error: a body too large for one packet needs a send-stream slot, and when the connection has none free the request is answered `500` with an empty body (packed like a small response). There are 128 slots per connection (`Connection.MAX_SEND_STREAMS`, fixed, not a config field), and a client is never granted more concurrent requests than that: `max_streams` past 128 is capped, and a stream still being answered keeps its credit. So a client that respects MAX_STREAMS does not see this `500`.

---

## Dispatch Models

| Model | Workers | Platform |
| :- | :- | :- |
| `.ASYNC` | one worker on the calling thread, one CID table for every connection | every platform |
| `.EPOLL` | per-core `SO_REUSEPORT` workers with epoll readiness | Linux |
| `.URING` | per-core `SO_REUSEPORT` workers with an io_uring completion loop | Linux |
| `.IOCP`, `.KQUEUE` | rejected with `ZixHttp3_Server_DispatchModelUnsupported` | not supported by `zix.Http3` |

### ASYNC

One worker owns the whole CID table, so a client 4-tuple change (connection migration) is just a new peer address on the same connection ID. Migration-safe. `workers` is ignored.

- On Linux the worker receives with `recvmmsg` and sends with `sendmmsg`. The socket wakes every 250 ms with no connection and every 5 ms with one, so the PTO resend, the idle sweep, and a cancel of `config.io` are seen without a datagram.
- On other targets the worker runs a portable loop on `std.Io.net` (one datagram per receive).
- A bind or allocation failure returns from `run()` as `ZixHttp3_Server_ResolveFailed`, `ZixHttp3_Server_BindFailed`, or `ZixHttp3_Server_OutOfMemory`. A cancel of `config.io` ends the loop.

### EPOLL

Each worker owns its own datagram socket, CID table, reassembly pool, and receive / send batches, with no cross-worker locking on the hot path. Workers are pinned to their CPU slot.

- All sockets bind in `run()` in worker order before any worker starts, so a bind failure returns from `run()` as `ZixHttp3_Server_ListenFailed`.
- The loop drains to EAGAIN. With no connection it waits 1000 ms, with one it wakes on the maintenance interval, so the stop flag and the PTO sweep are seen during an I/O lull.
- `reuseport_cbpf` attaches CPU steering to the socket group. A kernel that refuses it keeps the default hash and logs a WARN line.

### URING

Same per-core shape as `.EPOLL`, with a real io_uring completion loop: multishot `recvmsg` on a provided buffer ring when the kernel has it, else a pool of one-shot receives, and a double-buffered send batch (`UringTx`) so sends never block the loop.

- When a ring cannot start, that worker falls back to the epoll loop and logs it. This is a per-worker capability fallback, as in `zix.Udp`, and differs from the TCP engines, where `.URING` has no fallback.
- The wait is bounded by 1 s when the kernel supports `EXT_ARG`, so the stop flag is seen.

The per-core models fan out by 4-tuple hash, which is correct for a stateless request / response workload but is not connection-migration-safe on its own: a migrated datagram can hash to a worker that does not hold the connection. Per-core connection-ID steering is deferred (ADR-049 phase 3).

`workers` picks the per-core worker count (0 means one per available CPU, honoring cgroup / taskset affinity). A worker that stops returns the static pins its connections still hold, then frees its table, pool, and batches.

---

## Server Lifecycle

```mermaid
flowchart TD
    A["Server.init(handler, config)"] --> B["server.run()"]
    B --> C{"port == 0?"}
    C -- yes --> X["ZixHttp3_Server_PortNotConfigured"]
    C -- no --> D{"tls == null?"}
    D -- yes --> Y["ZixHttp3_Server_TlsRequired"]
    D -- no --> E{"model runs on this target?"}
    E -- no --> W["ZixHttp3_Server_DispatchModelUnsupported"]
    E -- yes --> F{"public_dir can be entered?"}
    F -- no --> V["ZixHttp3_Server_PublicDir*"]
    F -- yes --> G["install the static cache when public_dir is set"]
    G --> H["dispatch model: bind, receive, serve"]
    H --> I["run() returns, the cache it installed is shut down"]
```

- `init` only stores the handler and the config. No socket is opened.
- `run()` validates, binds, starts the worker or the workers, and blocks.
- `deinit()` is a no-op.

---

## Error Handling

`zix.Http3.Server.Error`:

| Error | Source | Meaning |
| :- | :- | :- |
| `ZixHttp3_Server_PortNotConfigured` | `run()` | `config.port` is 0 |
| `ZixHttp3_Server_TlsRequired` | `run()` | `config.tls` is null, QUIC has no cleartext mode |
| `ZixHttp3_Server_DispatchModelUnsupported` | `run()` | `.EPOLL` or `.URING` off Linux, or `.IOCP` / `.KQUEUE` |
| `ZixHttp3_Server_PublicDirNotFound` | `run()` | `config.public_dir` does not exist |
| `ZixHttp3_Server_PublicDirNotADirectory` | `run()` | `config.public_dir` is not a directory |
| `ZixHttp3_Server_PublicDirUnreadable` | `run()` | `config.public_dir` cannot be opened |
| `ZixHttp3_Server_ResolveFailed` | `run()` | `config.ip` is not an IP address |
| `ZixHttp3_Server_BindFailed` | `run()` | the `.ASYNC` socket could not bind |
| `ZixHttp3_Server_ListenFailed` | `run()` | a `.EPOLL` or `.URING` socket could not bind |
| `ZixHttp3_Server_OutOfMemory` | `run()` | no memory for a worker table, pool, or batch |
| `ZixHttp3_Server_SpawnFailed` | `run()` | a worker thread could not start |
| `ZixHttp3_Server_SetupFailed` | `run()` | a worker could not set up its epoll loop |

Each primitive module owns its own `Error` set named `ZixHttp3_<Module>_<Condition>` (for example `ZixHttp3_Packet_Truncated`, `ZixHttp3_Protection_Decrypt`, `ZixHttp3_Qpack_IntegerOverflow`, `ZixHttp3_H3_MessageError`). A record split into its own file owns its set too (`ZixHttp3_FlowLimit_FlowControlError`, `ZixHttp3_CryptoStream_CryptoBufferExceeded`).

---

## Handshake Overview

QUIC folds TLS 1.3 into the transport. The deterministic layers are pure-Zig from the RFCs, the TLS 1.3 message builders and key schedule are the existing, tested `tlz` code, only the framing changes (raw handshake bytes go into a CRYPTO frame instead of a TLS record).

| Step | What happens |
| :- | :- |
| Initial keys | Derived from the client's Destination Connection ID (RFC 9001 5.2), AES-128-GCM. |
| ClientHello | Reassembled from CRYPTO frames, X25519 key share and transport parameters read out. A CRYPTO frame ending past the 4096-byte buffer is refused (RFC 9000 7.5). |
| ServerHello | X25519 ECDHE, cipher / group negotiation, sealed into an Initial packet. The random bytes come from `std.Io.randomSecure`: with no entropy the ServerHello is skipped and a WARN line is logged. Handshake keys derived. |
| Handshake flight | EncryptedExtensions (ALPN `h3` + `quic_transport_parameters`), Certificate, CertificateVerify, Finished, all in one CRYPTO frame sealed with the Handshake keys. 1-RTT application keys derived. |
| 1-RTT | Short-header packets, application keys, requests served. |

When the send batch is full, the batch is flushed before the ServerHello or the flight is queued, so neither is dropped. The certificate can be ECDSA P-256, Ed25519, or RSA, from the same `tlz.Context` as the TCP engines (an RSA cert signs with `rsa_pss_rsae_sha256`). 0-RTT is rejected by default.

---

## Header Compression (QPACK)

The live path uses the QPACK static table plus literals only (RFC 9204). Requests are decoded, responses encoded, both with a Required-Insert-Count-0 / Base-0 field-section prefix (the two-zero-byte static-only prefix).

- Request decode: pulls `:method`, `:path`, and `accept-encoding` out of the HEADERS field section (indexed field line, or literal field line with a static name reference). A Huffman-encoded `:path` or `accept-encoding` value is decoded (RFC 7541 Appendix B) into scratch. `accept-encoding` is what a handler negotiates a pre-compressed response against.
- Response encode: maps the status code to a static-table index for `{103, 200, 304, 404, 503}`, spells any other status out as a literal, and, when the handler set `content_encoding`, appends the indexed `content-encoding` line (static index 42 br / 43 gzip), inside an HTTP/3 HEADERS frame followed by a DATA frame. The engine emits the header only: it never compresses, the handler serves an already-coded body.

The QPACK dynamic table is fully implemented and tested but not wired into the serve path: there is no non-zero dynamic-capacity config, so the encoder / decoder stay static-only.

---

## Flow Control and Loss Recovery

The 1-RTT send path respects the client's advertised limits and a real NewReno congestion controller.

- Flow control, send side: the server reads the client's `initial_max_data` and `initial_max_stream_data_bidi_local` from its transport parameters and never sends response bytes past them.
- Flow control, receive side: both one-time handshake budgets the server advertises are rolled forward as the client spends them, MAX_STREAMS for the bidirectional stream count and MAX_DATA for the connection-wide request bytes. A request stream still being answered or assembled keeps its credit, so a client never has more than `max_streams` open at once (at most 128). Each grant rides a reply once consumption crosses half its window, so a long-lived connection never stalls on stream credit and never deadlocks once the byte budget (`initial_max_data`) is spent.
- Loss recovery (RFC 9002): an RTT estimator, packet-reordering and time thresholds, a Probe Timeout with backoff, and a NewReno congestion window. A large response body is pumped across many 1-RTT packets bounded by the congestion window, and the pump stops while every slot of the sent-range ring is still unacknowledged. A coalesced packet (small responses, credit, SETTINGS) is copied into a per-worker pool until it is acknowledged, and goes out again when it is lost.
- Handshake: the flight is split over as many Handshake packets as the certificate chain needs. Past the 3x budget of an unvalidated address (RFC 9000 8.1) the rest waits until the client sends more. The ServerHello and the Handshake packets are kept until the client has them. A lost one goes out again: after an ACK that skips it, a Probe Timeout, or a repeated ClientHello.

Detail lives in [`docs/lld-http3-en.md`](lld-http3-en.md).

---

## Memory Model

| Scope | Allocator | Lifetime |
| :- | :- | :- |
| CID table (`demux.Table(Connection, 256)`) | `config.allocator` | Worker lifetime, one per worker |
| Per-connection state (`Connection`) | inside the CID table slot | Connection lifetime, fixed-size (no per-packet heap) |
| Reassembly pool (`reassembly.Pool`) | `config.allocator` | Worker lifetime, `max_pending_request_streams` slots of `max_request_stream_bytes` |
| Receive / send batches | `config.allocator` | Worker lifetime |
| Decode scratch | inside `Connection` | Reused per packet |
| Handler arena | the stack of the worker (`Context.ARENA_BYTES`, 4 KiB) | One handler call |
| Static file cache (opt-in) | one demand-paged mapping shared by every worker and every HTTP engine in the process | Until the server that installed it returns from `run()` |
| Static file snapshot | inside the cache slot, a demand-paged anonymous mapping bounded by `SNAPSHOT_MAX_BYTES` (8 MiB) | Cache entry lifetime, pinned while a response reads it |

The allocator must be general-purpose (e.g. `std.heap.smp_allocator`), the same requirement as the rest of the engine family. The CID table is fixed-capacity (256 connections per worker) with no per-packet allocation: a full table drops a new connection rather than growing.

---

## RFC Notes

- **RFC 9000 (QUIC transport)**: long / short headers, packet number reconstruction (Appendix A.3), variable-length integers (section 16), frames, streams, flow control, connection close, transport parameters.
- **RFC 9001 (QUIC-TLS)**: Initial secret derivation, packet protection (header protection + AEAD), the CRYPTO-frame handshake, key update.
- **RFC 9002 (QUIC recovery)**: RTT estimation, loss detection, Probe Timeout, NewReno congestion control.
- **RFC 9114 (HTTP/3)**: the framing and semantics layer (HEADERS / DATA / SETTINGS, control stream, message validation).
- **RFC 9204 (QPACK)** and **RFC 7541 (Huffman table)**: header compression.
- **RFC 8446 (TLS 1.3)**: the handshake and key schedule, reused from `tlz`.

---

## Examples

| File | Dispatch model | Port | Audience |
| :- | :- | :- | :- |
| `examples/http3_basic.zig` | `.ASYNC` | 9063 | `/`, a query sum `/baseline2`, a 256 KiB `/big` on the multi-packet send path, a brotli `/negotiated`, and a POST `/echo` |
| `examples/http3_static.zig` | `.ASYNC` | 9078 | static fallback from `./public/h3` with the cache on, a `.br` sibling, a 256 KiB file, and a 404 |

Build both with `zig build zix-example-http3`. Run them from the repo root so the demo certificate path (`examples/certs/ecdsa_p256_*.pem`) resolves.

---

## Logger Integration

`ServerConfig.logger: ?*Logger = null`. When set:

- `system(level, "http3", ...)` for the listening line, bind and setup failures, the handshake steps, a refused `reuseport_cbpf`, a uring worker falling back to epoll, and the served count when a worker stops.
- `access("http3", method, path, status, bytes, peer, "", "")` once per served request.

Without a logger, the lifecycle lines go to `std.log` and the access records are skipped.

See `docs/hld-logger-en.md` for the log line format and config details.

---

## Platform Support

- `.ASYNC` runs on every target: the batched `recvmmsg` / `sendmmsg` loop on Linux, the portable `std.Io.net` loop elsewhere.
- `.EPOLL` and `.URING` are Linux only.
- Windows and macOS are checked by cross compile.

---

## Not Yet Wired (deferred, RFC-completeness)

Several layers are implemented and unit-tested against the RFC vectors but not yet driven by the serve path. They are the building blocks for the next phase, kept as the full-RFC reference.

| Area | Note |
| :- | :- |
| QPACK dynamic table (`h3/qpack/qpack_dynamic.zig`) | Static-only live path, no non-zero capacity config |
| HTTP/3 semantics layer (`h3/h3.zig`) | Full message validation, GOAWAY, MAX_PUSH_ID. The live path handles the request framing in `h3/request.zig` |
| QUIC streams / CID pool (`quic/stream.zig`) | Send / receive state machines and NEW_CONNECTION_ID, for migration and CID pooling |
| ChaCha20-Poly1305, Retry, key update (`quic/crypto.zig`) | Live path is AES-128-GCM only |
| Per-core CID steering | ADR-049 phase 3: per-core connection-ID routing so the per-core models are migration-safe |
| Range requests on `public_dir` | Static responses are whole-file 200 only. `zix.Http1` and `zix.Http2` serve 206 / 416 (ADR-064) |

See ADR-049 / ADR-050 (`docs/adr-en.md`).

---

###### end of hld-http3
