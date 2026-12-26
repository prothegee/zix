# LLD: zix.Http3 (internal)

Internal implementation details for the HTTP/3 (QUIC) server. For the design see [`docs/hld-http3-en.md`](hld-http3-en.md), ADR-049, and ADR-050.

The tree is split by layer: `quic/` is the QUIC transport (crypto, packets, frames, flow, recovery, connection state), `h3/` is HTTP/3 (frames, QPACK, request decode, reassembly, response framing), `serve/` runs one datagram through the engine for every dispatch model, and `dispatch/` holds the three worker shapes. Every deterministic module is proven byte-exact against the RFC worked examples in its in-file tests.

A record or enum split out of a namespace file sits next to it, and the namespace file re-exports it (`packet.LongHeader` is `quic/LongHeader.zig`). Every module that can fail owns `pub const Error`, named `ZixHttp3_<Module>_<Condition>`, and a caller translates it once into its own set.

---

## File tree

```
src/zix/udp/http3
|
|___/dispatch
|   |___async.zig
|   |___epoll.zig
|   |___uring.zig
|   |___UringTx.zig
|   |___WorkerCtx.zig
|   |___WorkerState.zig
|
|___/h3
|   |___/qpack
|   |   |___decoder_instruction.zig
|   |   |___DynamicTable.zig
|   |   |___DynEntry.zig
|   |   |___Field.zig
|   |   |___huffman.zig
|   |   |___IndexedFieldLine.zig
|   |   |___IntResult.zig
|   |   |___LiteralNameRef.zig
|   |   |___qpack.zig
|   |   |___qpack_dynamic.zig
|   |   |___qpack_error.zig
|   |   |___StreamRegistry.zig
|   |
|   |___/reassembly
|   |   |___feed.zig
|   |   |___PendingStream.zig
|   |   |___Pool.zig
|   |   |___reassembly.zig
|   |
|   |___ControlStream.zig
|   |___DecodedRequest.zig
|   |___Field.zig
|   |___frame_type.zig
|   |___FrameWalk.zig
|   |___Framing.zig
|   |___GoawayTracker.zig
|   |___h3.zig
|   |___http3_error.zig
|   |___MaxPushIdTracker.zig
|   |___message_kind.zig
|   |___ParsedStream.zig
|   |___request.zig
|   |___request_state.zig
|   |___response.zig
|   |___role.zig
|   |___StreamFrame.zig
|   |___StreamPiece.zig
|   |___StreamRequest.zig
|
|___/quic
|   |___Ack.zig
|   |___AckRange.zig
|   |___AckTracker.zig
|   |___aead_id.zig
|   |___AesKeys.zig
|   |___AntiAmplification.zig
|   |___AppKeys.zig
|   |___ChaChaKeys.zig
|   |___close.zig
|   |___close_event.zig
|   |___close_state.zig
|   |___CongestionController.zig
|   |___ConnClose.zig
|   |___Connection.zig
|   |___ConnId.zig
|   |___ConnIdPool.zig
|   |___crypto.zig
|   |___CryptoStream.zig
|   |___demux.zig
|   |___endpoint.zig
|   |___flight.zig
|   |___flow.zig
|   |___FlightPacket.zig
|   |___FlowLimit.zig
|   |___frame.zig
|   |___frame_kind.zig
|   |___HandshakeFlight.zig
|   |___HandshakeKeys.zig
|   |___InitialKeys.zig
|   |___InitialSecrets.zig
|   |___key_action.zig
|   |___keyschedule.zig
|   |___KeyUsage.zig
|   |___LongHeader.zig
|   |___Maintenance.zig
|   |___NewConnId.zig
|   |___Opened.zig
|   |___packet.zig
|   |___ParsedFrame.zig
|   |___protection.zig
|   |___quic_tls.zig
|   |___recovery.zig
|   |___recv_event.zig
|   |___recv_state.zig
|   |___ReplyPool.zig
|   |___RetryKeyNonce.zig
|   |___RttEstimator.zig
|   |___send_event.zig
|   |___send_state.zig
|   |___SendStream.zig
|   |___SentRange.zig
|   |___SentRangeInfo.zig
|   |___serverhello.zig
|   |___ServerHello.zig
|   |___ServerInitial.zig
|   |___ShortHeader.zig
|   |___space.zig
|   |___stream.zig
|   |___stream_type.zig
|   |___transport_params.zig
|   |___TransportParams.zig
|   |___Varint.zig
|   |___varint.zig
|   |___ZeroRttPolicy.zig
|
|___/serve
|   |___event.zig
|   |___handshake.zig
|   |___maintenance.zig
|   |___pump.zig
|   |___ready.zig
|   |___respond.zig
|   |___serve.zig
|
|___clock.zig
|___Config.zig
|___content_encoding.zig
|___Context.zig
|___handler.zig
|___Http3.zig
|___log.zig
|___PathParam.zig
|___Request.zig
|___Response.zig
|___router.zig
|___Server.zig
|___static.zig
```

---

## Server.zig

### Fields and constructor

```zig
config: Config,
handler: HandlerFn,

pub fn init(handler: HandlerFn, config: Config) Self   // stores both, no error
pub fn deinit(self: *Self) void                        // no-op
pub fn run(self: *const Self) Error!void
```

`Server` is a plain record, not a generic factory. The dispatch files take the handler at runtime. `init` cannot fail, every check is in `run()`.

### run()

```
port == 0                 -> ZixHttp3_Server_PortNotConfigured
tls == null               -> ZixHttp3_Server_TlsRequired
switch dispatch_model:
    .ASYNC                -> ok on every target
    .EPOLL, .URING        -> off Linux: log, ZixHttp3_Server_DispatchModelUnsupported
    .IOCP, .KQUEUE        -> log, ZixHttp3_Server_DispatchModelUnsupported
gatePublicDir(config)     <- open and close public_dir, map FileNotFound / NotDir / other
owns_static = installStaticCache(config)
defer if owns_static: StaticCacheRegistry.shared.shutdown(io)
switch dispatch_model:
    .ASYNC -> dispatch/async.run(handler, config)
    .EPOLL -> dispatch/epoll.run(handler, config)
    .URING -> dispatch/uring.run(handler, config)
```

`installStaticCache` returns true only when this call built the table. `.DISABLED` (ttl 0), `.MISMATCHED` (another server installed different settings), and an install failure each log a WARN line and leave static serving off. `.ALREADY_INSTALLED` keeps the existing cache and does not own its shutdown.

### Error translation

| Dispatch error | Server error |
| :- | :- |
| `ZixHttp3_Async_ResolveFailed`, `ZixHttp3_Epoll_ResolveFailed`, `ZixHttp3_Uring_ResolveFailed` | `ZixHttp3_Server_ResolveFailed` |
| `ZixHttp3_Async_BindFailed` | `ZixHttp3_Server_BindFailed` |
| `ZixHttp3_Epoll_ListenFailed`, `ZixHttp3_Uring_ListenFailed` | `ZixHttp3_Server_ListenFailed` |
| `ZixHttp3_Async_OutOfMemory`, `ZixHttp3_Epoll_OutOfMemory`, `ZixHttp3_Uring_OutOfMemory` | `ZixHttp3_Server_OutOfMemory` |
| `ZixHttp3_Epoll_DispatchModelUnsupported`, `ZixHttp3_Uring_DispatchModelUnsupported` | `ZixHttp3_Server_DispatchModelUnsupported` |
| `ZixHttp3_Epoll_SpawnFailed`, `ZixHttp3_Uring_SpawnFailed` | `ZixHttp3_Server_SpawnFailed` |
| `ZixHttp3_Epoll_SetupFailed`, `ZixHttp3_Uring_SetupFailed` | `ZixHttp3_Server_SetupFailed` |

---

## Config.zig and Http3.zig

`Config.zig` is the server config record, exported as `zix.Http3.ServerConfig`. The field list and defaults are in the HLD and in [`docs/zix-config-en.md`](zix-config-en.md). `max_pending_request_streams` and `max_request_stream_bytes` default to `reassembly.DEFAULT_PENDING_STREAMS` (16) and `reassembly.DEFAULT_STREAM_BYTES` (8192).

`Http3.zig` is the namespace: the server surface (`Server`, `HandlerFn`, `Request`, `Response`, `Context`, `ContentEncoding`, `ServerConfig`, `DispatchModel`, `Router`, `Route`, `pathParam`), the 21 primitive namespaces, and `tls_key_schedule` / `tls_handshake` (re-exports of `tlz.key_schedule` and `tlz.handshake`).

---

## Request.zig, Response.zig, Context.zig, content_encoding.zig, PathParam.zig

```zig
// Request.zig
method: []const u8,
path: []const u8,
authority: []const u8 = "",
body: []const u8 = "",
body_received: u64 = 0,
body_complete: bool = true,
accept_encoding: []const u8 = "",

// Response.zig
status: u16 = 200,
body: []const u8 = "",
content_type: []const u8 = "text/plain",
content_encoding: ContentEncoding = .identity,
sent: bool = false,

// Context.zig
stream_id: u64,
deadline_ns: ?u64 = null,
io: std.Io,
allocator: std.mem.Allocator,          // stack arena of ARENA_BYTES (4096)
public_dir: []const u8 = "",
static_slot: ?u32 = null,              // the pin handed back to the engine
```

- `Request.bodyReceived()` and `bodyComplete()` read the two engine fields.
- `Response.send(body)` stores the body and sets `sent`. It returns `void`: the engine frames the response after the handler returns.
- `Context.withTimeout(ms)` and `setTimeout(ms)` set `deadline_ns` to `clock.wallClockNs()` plus `ms`, saturating at the u64 max. `withDeadline(ns)` sets it directly. `isExpired()` and `timedOut()` compare it with the wall clock.
- `ContentEncoding` is `identity`, `gzip`, `br`. `h3/response.zig` re-exports it as `response.ContentEncoding`.
- `PathParam` is one captured `:name` and its value.

---

## handler.zig and router.zig

```zig
pub const HandlerFn = *const fn (req: *const Request, res: *Response, ctx: *Context) anyerror!void;

pub inline fn invokeHandler(handler, req, res, stream_id, io, deadline_ns, public_dir) ?u32
```

`invokeHandler` builds the `Context` on a fresh stack arena of `Context.ARENA_BYTES`, runs the handler, and turns an error into one 500 with an empty body when `res.sent` is false. It returns `ctx.static_slot` instead of releasing it: the handler call ends long before a static body is sent.

`Router(routes)` is the comptime factory. `RouteKind` is `EXACT`, `PREFIX`, `PARAM`. `Route` is `path`, `handler`, `kind = .EXACT`.

```
dispatch(req, res, ctx):
    path = req.path up to '?'
    EXACT: StaticStringMap lookup                   -> handler
    PARAM: first registered route whose segments match, captures into a
           threadlocal store sized at comptime to the largest PARAM route -> handler
    PREFIX: longest registered prefix on a '/' boundary -> handler
    no match: static.fallback(req, res, ctx, path) or 404
```

`pathParam(name)` reads the store of the current dispatch.

---

## static.zig

The `public_dir` fallback (ADR-064), called from `Router.dispatch` after every route misses and before the 404.

```zig
pub fn serve(req: *const Request, res: *Response, ctx: *Context, req_path: []const u8) bool
pub fn fallback(req: *const Request, res: *Response, ctx: *Context, path: []const u8) bool
pub fn releasePin(slot: ?u32) void
```

`serve` rejects `..`, an absolute path, and an empty path, asks the shared cache (`StaticCacheRegistry.shared.instance()`, `StaticCache.acquireMapped`) for a snapshot of the resolved file, negotiates a `.br` or `.gz` sibling against `accept_encoding`, sets the content type and coding, calls `res.send(snapshot)`, and records the pinned slot on `ctx.static_slot`. It returns false (so the router sends its 404) for an unsafe path, an absent file, a file past `SNAPSHOT_MAX_BYTES`, a full cache table, or no cache installed at all. The cache clock is `std.Io.Clock` awake milliseconds and the window is `StaticCacheRegistry.shared.ttl_ms`, like the http1 and http2 static paths.

There is no uncached path, because there is no other body source that outlives the handler. `releasePin(slot)` is the counterpart the engine calls when the body is finished with (`StaticCache.releaseSlot`), and it accepts a null slot so callers need no guard.

`serve/respond.zig` owns the pin after the handler and releases it down whichever path the response takes: immediately when the whole response fitted one packet (its bytes are already copied into the packet), immediately when no send-stream slot was free (the body will never be sent), or by handing it to `SendStream.static_slot` for the pump to hold until the last range is acknowledged.

---

## clock.zig and log.zig

- `clock.wallClockNs()`: wall time in nanoseconds since the Unix epoch, the base of `Context.deadline_ns` (`RtlGetSystemTimePrecise` on Windows).
- `clock.nowUs()`: monotonic microseconds for RTT samples and loss deadlines (the performance counter on Windows). `recovery.nowUs` is this function.
- `log.logSystem(config, level, fmt, args)`: `logger.system(level, "http3", ...)` when a logger is set, else `std.log` at the same level.
- `log.writeAccessRecord(config, req, res, peer)`: one `logger.access("http3", method, path, status, body length, peer host, "", "")` per served request. Skipped without a logger.

---

## quic/crypto.zig

The deterministic crypto bottom of the QUIC stack (RFC 9001). Pure functions plus one usage-accounting record, no connection state. Records: `AesKeys`, `ChaChaKeys`, `InitialSecrets`, `RetryKeyNonce`, `KeyUsage`. Enums: `aead_id`, `key_action`.

- `initial_salt` (RFC 9001 5.2, the standard keeps its name) and `initialSecrets(dcid)`: HKDF-Extract(salt, ikm=dcid), then `expandLabel` with `"client in"` / `"server in"` to split the client and server Initial secrets.
- `expandLabel(out, secret, label, context)`: the TLS 1.3 HKDF-Expand-Label form (RFC 8446 7.1), the `"tls13 "` prefix plus the label.
- `AesKeys { key: [16]u8, iv: [12]u8, hp: [16]u8 }` with `fromSecret`: derives the packet key, IV, and header-protection key via the `"quic key"` / `"quic iv"` / `"quic hp"` labels (RFC 9001 5.1). `ChaChaKeys` is the wider ChaCha20 sibling (implemented, not wired).
- `aeadNonce(iv, packet_number)`: XOR the packet number into the low bytes of the IV (RFC 9001 5.3).
- `headerMaskAes(hp, sample)`: the header-protection mask, AES-ECB(hp, sample) (RFC 9001 5.4.1). `headerMaskChaCha` is the ChaCha20 form (not wired).
- Deferred but tested: `retryTag` / `retryKeyNonce` (Retry integrity, RFC 9001 5.8, `RETRY_SECRET`), `nextKeyUpdateSecret` (key ratchet, 6.1), `KeyUsage` with `confidentialityLimit` / `integrityLimit` (AEAD usage limits, 6.6, `CONFIDENTIALITY_DISREGARDED`).
- Value constants: `HASH_LENGTH`, `RETRY_SECRET`, `CONFIDENTIALITY_DISREGARDED`.

The live path is AES-128-GCM only.

---

## quic/varint.zig and Varint.zig

QUIC variable-length integers (RFC 9000 section 16). The top two bits of the first byte give the base-2 log of the length (1 / 2 / 4 / 8 bytes), the rest is the value in network order.

- `Varint { value: u64, len: usize }`, `read(data)` decodes (`ZixHttp3_Varint_Truncated` on a short buffer), `write(out, value)` encodes at the minimal length (`encodedLen` picks it), setting the `0x00` / `0x40` / `0x80` / `0xc0` prefix bits.

---

## quic/packet.zig, LongHeader.zig, ShortHeader.zig

Long / short header parsing and packet numbers (RFC 9000 section 17).

- `parseLongHeader(data)`: validates the Header Form bit, the Fixed Bit (MUST be 1, else discard), reads the 4-byte version, DCID and SCID (each length capped at 20), and returns a `LongHeader` with `packet_type` (0 = Initial, 2 = Handshake) plus the leftover `rest`. Errors: `ZixHttp3_Packet_WrongHeaderForm`, `FixedBitZero`, `ConnectionIdTooLong`, `Truncated`.
- `firstPacketLen(data)`: the length of the first packet of a datagram (RFC 9000 12.2), read from the Length field of a long header. A short header packet, and one that does not parse, takes the whole rest.
- `decodePacketNumber(largest_pn, truncated_pn, pn_nbits)`: RFC 9000 Appendix A.3 packet number reconstruction. Computes `expected = largest_pn + 1`, a half-window around it, and the candidate `(expected & ~mask) | truncated_pn`, then adjusts by one window if the candidate falls outside the half-window. The window comparison is done in signed `i128`, not `u64`, so a small packet number does not underflow.
- `packetNumberLength`, `ShortHeader`, and `parseShortHeader` are the full-RFC reference (implemented and tested). The live path parses the short header inside `protection.openShort`.

---

## quic/frame.zig, space.zig, frame_kind.zig, ParsedFrame.zig

QUIC transport frame parsing (RFC 9000 sections 12 / 19).

- `parseFrame(data)` reads one frame into a `ParsedFrame` (the `frame_kind.Frame` union plus the bytes it used): `0x00` PADDING (coalesces a run of zeros), `0x01` PING, `0x06` CRYPTO (offset + length + data), `0x07` NEW_TOKEN (validated, non-empty), `0x08..0x0f` STREAM (the OFF / LEN / FIN bit-flag scheme). An unknown frame type is `ZixHttp3_Frame_FrameEncodingError`.
- `space.Space` (initial / handshake / zero_rtt / one_rtt) and `framePermittedIn` model the RFC 9000 Table 3 per-space permission matrix. Implemented and tested, not enforced on the serve path yet.

This file is QUIC-transport frames only. ACK lives in `flow.zig`, close frames in `close.zig`, HTTP/3 frames in `h3/`.

---

## quic/flow.zig, FlowLimit.zig, AckRange.zig, Ack.zig

Flow control, ACK, and path validation (RFC 9000 4 / 19.3 / 19.17).

- `FlowLimit { limit, used }`: `consume(end)` returns `ZixHttp3_FlowLimit_FlowControlError` past the limit, `advertise(new_limit)` only ever increases.
- `parseAck(data, ack_delay_exponent)`: parses ACK type 0x02 / 0x03 (0x03 carries ECN counts) into an `Ack`, resolving the relative range encoding (smallest = largest - range, next largest = previous smallest - gap - 2) into absolute inclusive `AckRange`s, and decodes the delay with the ack-delay exponent. An ACK with more than 16 ranges keeps the 16 largest: older ranges are checked, consumed, and dropped, and their packets count as unacked.
- `parsePathData` / `pathValidates`: PATH_CHALLENGE / PATH_RESPONSE echo (implemented, not yet driven by the migration path).

Incoming MAX_DATA (0x10) / MAX_STREAM_DATA (0x11) frames (the client's grants for the server's replies) are applied in `serve/maintenance.zig` (`applyStreamCredit`). The outgoing grants (the server rolling its own one-time handshake budgets forward) live in `Connection.zig`: `replenishBidiStreams` for the MAX_STREAMS stream-count credit and `replenishMaxData` for the MAX_DATA byte credit, fed by `h3/request.zig` (`streamBytes`) and encoded by `h3/response.zig` (`buildMaxStreams` / `buildMaxData`). The per-stream grant is `PendingStream.replenishStreamData`, encoded by `buildMaxStreamData` (0x11) and sent while a request is still arriving: nothing else would carry it, since a held request has no reply yet.

---

## quic/stream.zig and its records (deferred)

Stream ID namespace and send / receive state machines (RFC 9000 2 / 3 / 5.1.1), plus a connection-ID pool with `active_connection_id_limit`. Enums: `stream_type`, `send_state`, `send_event`, `recv_state`, `recv_event`. Records: `NewConnId`, `ConnIdPool`.

- `streamType(id)` by `id & 0x03`: client_bidi (0), server_bidi (1), client_uni (2), server_uni (3).
- `sendTransition` / `recvTransition`: the Figure 2 / Figure 3 state machines as pure transition functions (a `null` result is an illegal event).
- `parseNewConnectionId` requires the whole CID and the 16-byte reset token (`ZixHttp3_Stream_Truncated` otherwise). `ConnIdPool.onNewConnectionId` returns `ZixHttp3_ConnIdPool_ConnectionIdLimitError` past the limit.

Implemented and unit-tested, not wired into the serve path (the engine does not migrate or pool CIDs). NEW_CONNECTION_ID is skipped when parsing requests.

---

## quic/close.zig and its records

Connection close, stateless reset, and anti-amplification (RFC 9000 19.19 / 10.2 / 10.3 / 8.1). Records: `ConnClose`, `AntiAmplification`. Enums: `close_state`, `close_event`.

- `parseConnectionClose`: type `0x1c` (QUIC, carries a Frame Type field) or `0x1d` (application, no Frame Type), into a `ConnClose`.
- `CloseState` (open / closing / draining / closed) and `closeTransition(state, event)`: the RFC 9000 10.2 termination state machine. `maySendInState` is false for draining.
- `AntiAmplification { received, sent, validated }`: `maySend(bytes)` is `validated or sent + bytes <= 3 * received`, the 3x cap before address validation (RFC 9000 8.1). `initialDatagramValid(size)` enforces the 1200-byte client Initial floor.
- `isStatelessReset` compares the token in constant time (RFC 9000 10.3.1). `resetSizeAllowed` is its amplification guard.

---

## quic/keyschedule.zig, HandshakeKeys.zig, AppKeys.zig

The QUIC handshake key schedule (RFC 8446 7.1 secret tree + RFC 9001 5.1 quic labels). Reuses `tlz.key_schedule` (`Transcript`, `HkdfSha256`, `deriveSecret`) for the TLS 1.3 machinery, then layers the QUIC per-level key derivation on top via `crypto.AesKeys.fromSecret`.

- `handshakeKeys(shared, transcript_hash)`: `early = Extract(0, 0)`, `derived = deriveSecret(early, "derived", "")`, `handshake_secret = Extract(derived, shared)`, then `"s hs traffic"` / `"c hs traffic"` traffic secrets, returning `HandshakeKeys { server, client, handshake_secret, server_traffic, client_traffic }`.
- `applicationKeys(handshake_secret, transcript_through_finished)`: the 1-RTT master secret and `"s ap traffic"` / `"c ap traffic"` application secrets, returning `AppKeys { server, client }`.

---

## quic/quic_tls.zig and its records

The join between the TLS 1.3 handshake and QUIC (RFC 9001 section 4): the handshake messages ride CRYPTO frames, not TLS records. Records: `CryptoStream`, `InitialKeys`, `ZeroRttPolicy`. Enum: `endpoint`.

- `CryptoStream { buf: [4096]u8, present: [4096]bool }`: reassembles CRYPTO frames by offset, idempotent on overlap / duplicate. `insert(offset: u64, data) Error!void` writes nothing and returns `ZixHttp3_CryptoStream_CryptoBufferExceeded` (RFC 9000 7.5) when the frame ends past the buffer. `readableLen` and `readable` give the contiguous prefix. This is live (the Initial-level stream lives on the `Connection`).
- `quicKey`, `clientInitialSecret`, `tlsVersionAcceptable` (`TLS_1_3`), `InitialKeys` (the 4.9.1 Initial-key discard tracker), and `ZeroRttPolicy` (`DEFAULT_ZERO_RTT` rejects 0-RTT) are implemented and tested but not yet gating the serve path.

---

## quic/serverhello.zig, ServerHello.zig, ServerInitial.zig

ServerHello generation, the start of the server send path.

- `buildServerHello(...)`: from the parsed ClientHello, run the server side of X25519 ECDHE, `tlz.handshake.negotiate` + `serializeServerHello`, and wrap the ServerHello in a CRYPTO frame at offset 0. Updates the transcript with ClientHello + ServerHello and derives Handshake keys via `keyschedule.handshakeKeys`. Returns a `ServerHello`: the frame, the ECDHE shared secret, the Handshake keys, and the transcript. Handles the common X25519 path. The engine uses this one, because a packet sent again needs the frame, not the sealed bytes.
- `buildServerHelloInitial(...)`: `buildServerHello`, then `protection.sealInitial` under packet number 0. Returns a `ServerInitial`: the packet bytes and the same handshake state.

---

## quic/flight.zig

The server's Handshake-level TLS flight.

- `encodeTransportParams(...)`: the QUIC transport parameters (RFC 9000 18.2): `original_destination_connection_id` (0x00) and `initial_source_connection_id` (0x0f) carry the client's first DCID and the server SCID byte-exact, plus `max_idle_timeout` (0x01), `initial_max_data` (0x04, `INITIAL_MAX_DATA` 1 MiB), the three `initial_max_stream_data_*` (0x05 / 0x06 / 0x07, `INITIAL_MAX_STREAM_DATA` 256 KiB), and `initial_max_streams_bidi` / `_uni` (0x08 / 0x09).
- `buildEncryptedExtensions(...)`: EncryptedExtensions with the ALPN `h3` extension and the `quic_transport_parameters` extension (0x0039), hand-built here because QUIC needs both.
- `buildHandshakeFlight(...)`: EncryptedExtensions + `tlz.certificate.buildCertificateChain` + `buildCertificateVerify` + `buildFinished`, each fed into the transcript, written back to back into `out`. The caller splits and seals them. A flight past `out` returns null before any write, `MAX_FLIGHT_BYTES` (10 KiB) holds every chain `tlz` accepts.

---

## quic/transport_params.zig and TransportParams.zig

Client transport parameter parsing (RFC 9000 18). The server must respect the limits the client advertises before sending.

- `parse(ext_body)` walks the varint-framed (id, length, value) entries into a `TransportParams` with the four the response path needs: `initial_max_data` (0x04), `initial_max_stream_data_bidi_local` (0x05, the limit for the server's reply on the client-initiated bidi request stream), `ack_delay_exponent` (0x0a, default 3, clamped to 0..20), and `max_udp_payload_size` (0x03, floored at `MIN_UDP_PAYLOAD_SIZE` 1200, default `DEFAULT_MAX_UDP_PAYLOAD_SIZE`). Every other parameter is skipped.
- `fromClientHello(client_hello)` finds the `EXTENSION_TYPE` (0x0039) extension by walking the ClientHello structure.

---

## quic/protection.zig and Opened.zig

Removes / applies header protection and AEAD, the inverse pair around the packet number (RFC 9001 5.3 / 5.4). AES-128-GCM throughout.

Open (receive):

- `openInitial` (packet_type 0), `openHandshake` (packet_type 2), `openShort` (1-RTT). Each samples 16 ciphertext bytes at `pn_offset + 4`, computes the mask with `crypto.headerMaskAes`, unmasks the first byte (low 4 bits for a long header, low 5 for a short header) and the packet-number bytes, builds the nonce, and AEAD-decrypts with the unprotected header as associated data, returning `Opened { packet_number, payload }`. `openShort` reconstructs the packet number with `packet.decodePacketNumber` when a `largest_pn` is tracked.
- A long header parse error keeps its condition: `ZixHttp3_Protection_WrongHeaderForm`, `FixedBitZero`, `ConnectionIdTooLong`, `Truncated`. A failed AEAD is `ZixHttp3_Protection_Decrypt`.

Seal (send):

- `sealInitial`, `sealHandshake`, `sealShort`: check the size of `out` first, then build the header, sample and mask, and AEAD-encrypt. An `out` too small is `ZixHttp3_Protection_Truncated` with nothing written. `SHORT_SEAL_OVERHEAD_MAX` bounds the 1-RTT overhead (`1 + 20 + 4 + TAG_LEN`).

---

## quic/recovery.zig, RttEstimator.zig, CongestionController.zig

Sender-side loss detection and congestion control (RFC 9002). Integer microseconds and integer bytes throughout, so every value is exact.

- `RttEstimator.onSample`: the RFC 9002 5.1..5.3 EWMA (`smoothed = (7*smoothed + adjusted)/8`, `rttvar = (3*rttvar + |smoothed - adjusted|)/4`), with the ack-delay adjustment. The start value is `INITIAL_RTT_US`.
- `packetLost`: lost when `largest_acked - packet_number >= PACKET_THRESHOLD` (3) or the time-since-sent passes `lossTimeThreshold` (`9/8 * max(smoothed, latest)`, floored at `GRANULARITY_US`).
- `computePto` (`smoothed + max(4*rttvar, granularity) + max_ack_delay`, default `DEFAULT_MAX_ACK_DELAY_US`) and `ptoWithBackoff` (`base << backoff`, capped by `Connection.MAX_PTO_BACKOFF`, a 64x backoff).
- `CongestionController` (NewReno): `congestion_window` starts at `max(config initial window, 2 * max_datagram_size)`, `onAckedBytes` grows it (slow start adds the acked bytes, congestion avoidance adds `mds * acked / cwnd`), `onCongestionEvent` halves it into `ssthresh`, `onPersistentCongestion` collapses it to the minimum (`PERSISTENT_CONGESTION_THRESHOLD`). The window bounds `pumpStream` against `bytes_in_flight`.

---

## quic/demux.zig and ConnId.zig

A QUIC connection is keyed by its Destination Connection ID, not by a socket.

- `ConnId { bytes: [20]u8, len: u8 }` with `fromSlice` (truncates to 20) and `eql`.
- `Table(T, capacity)`: a fixed-capacity store (no allocation, returns null on overflow) with an embedded open-addressing hash index (load factor 0.5, `SLOT_CAPACITY` buckets, Wyhash-keyed, tombstone deletion) for O(1) find, so a per-packet demux does not cost a linear scan. `put` inserts, `find` looks up, `addAlias` adds a second key resolving to an existing slot (used to alias the server SCID onto the connection after ServerHello), `remove` tombstones every bucket pointing at the slot. The probe stops after one lap, so on a full index `put` returns null and `addAlias` adds nothing.
- Production instance: `serve.ConnTable = demux.Table(Connection, MAX_CONNECTIONS)` (256), one per worker, heap-allocated. A new connection is created when a long-header Initial packet (packet_type 0) arrives for an unknown DCID.

`.ASYNC` runs one worker that owns the whole table, so a connection migration (a 4-tuple change) is just a new peer address on an existing CID, with no cross-core routing.

---

## quic/Connection.zig and its records

`Connection` ties the layers together: the Initial keys, the CRYPTO reassembly stream, the RTT estimator and congestion controller, the anti-amplification budget and close state, and the HTTP/3 control stream. It is fixed-size (no per-packet heap), stored inside the CID table slot. Records: `SendStream`, `SentRange`, `SentRangeInfo`, `ReplyPool`, `HandshakeFlight`, `AckTracker`, `Maintenance`.

Handshake phase is tracked by flags set on the send path (in `serve/handshake.zig`) rather than a single enum: `server_hello_sent`, `handshake_ready` (Handshake keys derived), `app_ready` (1-RTT keys derived), then `close_state`.

Key fields and methods:

- `dcid`, `our_scid`, `peer_scid`, `peer_addr` (overwritten per received datagram, so a 4-tuple change transparently retargets sends), `initial_client` / `initial_server`, `hs_keys`, `app_keys`, `handshake_transcript`.
- `AckTracker { largest_pn, received_mask: u64 }`: a 64-bit sliding bitmask of received packet numbers (bit 0 = largest), so the server emits honest ACK ranges.
- `SendStream` (up to `MAX_SEND_STREAMS` = 128 per connection): a response body streamed across packets (`stream_id`, `status`, `body`, `content_encoding`, `content_len`, `sent`, `high_water`, `stream_limit`, `unacked`, `static_slot`). The prefix is rebuilt per packet, so `content_encoding` is stored to keep the `content-encoding` header consistent across a resumed body. `static_slot` is the static cache pin backing `body` when the response came from `public_dir`.
- `releaseStaticPin(stream)` / `releaseAllStaticPins()`: hand a retired stream's cache pin back so the entry can expire. The first is idempotent by clearing the slot, since a stream can retire down more than one path. Both are called only where the stream is provably finished with: `onAckFrame` when a stream completes, the idle sweep when a connection goes away, and `WorkerState.close` when a worker stops.
- `SentRange` ring (`MAX_SENT_RANGES` = 128 entries): the loss-detection log. An entry is a stream range (`SentRangeInfo`), or a coalesced packet with its copy in `ReplyPool` (`reply_slot`). `hasRangeRoom` moves the cursor to a free slot, and the pump stops when there is none: an overwritten range could never be resent. `recordSentRange` still drops an entry it has to overwrite from `bytes_in_flight` and the owning stream's `unacked`.
- `ReplyPool` (`DEFAULT_SLOTS` = 1024 per worker, `COALESCE_PAYLOAD_MAX` bytes each): copies of the coalesced packets and of the handshake packets not acknowledged yet. A small body may sit in a handler scratch the next request overwrites, so the payload is copied. The slab is touched only when used. With no free slot the packet still goes out, a loss of it is then not repaired.
- `HandshakeFlight` (`MAX_PACKETS` = 13 `FlightPacket` records): the ServerHello and the Handshake packets the client does not have yet. A packet is `waiting` until it is sent, and again once it is lost. `onAck` drops what arrived and gives an RTT sample, `onTimer` marks packets overtaken by an ACK, or all of them after a Probe Timeout with backoff, and `onRepeatedHello` marks all of them when the client repeats its ClientHello (RFC 9002 6.2.3). A packet sent again takes a new packet number.
- `onHandshakeAck`, `flightDue`, `endFlight`: the connection side of it. The first 1-RTT packet that opens ends the flight, its keys need the whole of it.
- `sendStreams()`: the part of `send_streams` that may hold an active stream (`send_streams_end`), so a connection with small responses only walks none.
- `replenishBidiStreams(highest_bidi_id, window, assembling)`: the rolling MAX_STREAMS credit. `window` is `serve.streamWindow(config)`: `max_streams` capped at `MAX_SEND_STREAMS`. A stream still being answered (an active `SendStream`) or assembled (`assembling`) holds its credit, so the grant is the finished streams plus `window`. It returns the new cumulative value once at least half a window can be granted (else `null`). `bidiCreditLow` is the cheap check in front of it.
- `replenishMaxData(bytes_received, window)`: the rolling MAX_DATA credit, the byte twin of the stream-count credit above. Accumulates the STREAM-frame payload bytes each packet carried and, once consumption crosses half the current window, raises the cumulative grant to `consumed + window` and returns the new value (else `null`). Retransmitted bytes may be counted twice, which only grants credit early.
- `onAckFrame(ack, now_us)`: samples RTT from the packet matching `ack.largest`, retires acked ranges, credits `cc.onAckedBytes`, resets the PTO backoff, and declares loss for still-outstanding earlier ranges (`recovery.packetLost`), rewinding those streams and calling `cc.onCongestionEvent()` once per ACK if any loss occurred.
- `onMaintenance(now_us, max_idle_us)`: returns a `Maintenance`. On Probe Timeout it declares outstanding ranges lost and rewinds the streams for retransmission (a coalesced packet is marked `lost`), but does NOT cut the congestion window (a PTO is not a congestion signal, RFC 9002 6.2). Loss never evicts a connection. It reports idle only on idle-timeout silence or a `draining` / `closed` close state.
- `sendDatagramSize(config_max, ceiling)`: the smallest of the config, the client's `max_udp_payload_size`, and the ceiling, at least 1200.

---

## h3/qpack/qpack.zig and its records (live, static-only)

QPACK static-table field lines (RFC 9204). A static-only field section uses a Required-Insert-Count-0 / Base-0 prefix (two zero bytes). Records: `IntResult`, `Field`, `StreamRegistry`, `IndexedFieldLine`, `LiteralNameRef`.

- `decodePrefixedInt` / `encodePrefixedInt`: the RFC 7541 5.1 prefixed integer every representation rides on. More than 9 continuation bytes is `ZixHttp3_Qpack_IntegerOverflow`.
- `STATIC_TABLE`: the leading 44 entries (indices 0..43) of RFC 9204 Appendix A, covering the pseudo-headers plus common fields (`:method` GET/POST/etc. at 17..21, `:status` 200/304/404/503 at 25..28, `:path` at 1, `:authority` at 0), and the content-negotiation entries used by the serve path: `accept-encoding` (index 31, request input) and `content-encoding` br / gzip (indices 42 / 43, response output).
- `decodeIndexedFieldLine` (RFC 9204 4.5.2) and `decodeLiteralNameRef` (4.5.4) for decode, `encodeStaticIndexedFieldLine` for encode.
- `StreamRegistry`: the at-most-one encoder / decoder stream check (`ENCODER_STREAM_TYPE`, `DECODER_STREAM_TYPE`, implemented, not enforced yet).

---

## h3/qpack/qpack_dynamic.zig and its records (deferred)

The dynamic table and decoder-stream instructions (RFC 9204 3.2 / 4.4). Records: `DynEntry`, `DynamicTable`. Enums: `decoder_instruction`, `qpack_error`.

`DynamicTable` (append-with-eviction, `ENTRY_OVERHEAD` 32 bytes per entry, `setCapacity`, at most 64 entries: an insert past them is `ZixHttp3_DynamicTable_EncoderStreamError`, and `evictOldest` on an empty table does nothing), the Required-Insert-Count / Base transform, and the Section Acknowledgment / Stream Cancellation / Insert Count Increment decoder instructions, plus the QPACK error codes. Fully implemented and unit-tested, not wired: there is no non-zero dynamic-capacity config, so the live path is static-only.

---

## h3/qpack/huffman.zig (live)

The RFC 7541 Appendix B Huffman decoder QPACK shares with HPACK, used for string literals (a request `:path` arrives Huffman-encoded).

- `decode(out, input)`: walks the bitstream MSB-first, emitting a symbol the moment the accumulated bits match a code of that exact length. The 256-symbol code table is bucketed and sorted by bit length in a comptime block, so decode only scans the bucket for the current bit length. The trailing padding must be at most 7 bits, all ones (RFC 7541 5.2), else the result is null. Also null on output overflow or an unresolvable code past 30 bits. `serve/respond.buildRequest` calls it into the connection's path scratch when the request carries the Huffman flag.

---

## h3/request.zig and its records (live)

Decodes a request out of a decrypted 1-RTT payload. Records: `DecodedRequest`, `StreamRequest`, `StreamPiece`, `ParsedStream`, `StreamFrame`, `FrameWalk`.

- `parseRequests(payload, out)`: scans for client-initiated bidi STREAM frames (`stream.id & 0x03 == 0`), decoding each in arrival order up to `MAX_REQUESTS_PER_PACKET` (96). `parseRequest` returns the first. `parseStreamFrame` returns null on an empty buffer or a frame that is not STREAM.
- `decodeRequestStream` walks the HTTP/3 frames inside the stream data for the first HEADERS frame (type 0x01), and `decodeHeaders` QPACK-decodes the field section, reading the RIC / Base prefix and then indexed or literal-name-ref field lines. It captures `:method`, `:path`, and `accept-encoding`, stopping once all three are in hand.
- The walk continues past HEADERS for the DATA frames (type 0x00) that carry the request body. The first one is kept as `body` (a slice into the payload, no copy) and every one of them is counted into `body_received`, so a body split across frames is delivered in part and reported short rather than silently truncated. DATA before HEADERS is refused (H3_FRAME_UNEXPECTED), a trailing field section ends the walk, and a malformed or truncated frame after HEADERS ends it too.
- A peer frame length is a u64 compared against the bytes left before any cast, so a length past 4 GiB cannot panic a 32-bit target.
- `FrameWalk` is that walk, shared so both decodes agree on what a frame is and when a frame ran past the bytes that arrived. `decodeAssembledRequest(stream_data, ended)` is the second decode: given a buffer the caller owns, it moves each DATA payload up behind the previous one so a body written as several DATA frames becomes one slice.
- `DecodedRequest { method, path, path_huffman, accept_encoding, accept_encoding_huffman, body, body_received, body_complete }` carries the Huffman flags through, expanded later by `serve/respond.buildRequest`, which maps the whole set onto the handler's `Request`.
- `body_complete` is decided in two halves: `decodeRequestStream` vouches that the frames read out whole and that `body` holds every byte counted, and the caller adds what only the STREAM frame knows, the FIN bit at offset 0 (`ParsedStream` carries both).
- `parseStreamPieces(payload, out)` is what the serve path walks: every client bidi STREAM frame as a `StreamPiece` with its offset, its FIN bit, its raw bytes, and a decoded request when the bytes start the stream. `decodeStreamRequest(stream_data, ended)` decodes either one packet's stream bytes or bytes reassembled across packets.

---

## h3/reassembly/ (live)

Holds a request whose client has not finished sending it. A client with a body commonly writes its HEADERS frame in one packet and its DATA frame in the next, so answering the head would run the handler with an empty body. Files: `reassembly.zig` (namespace and constants), `Pool.zig`, `PendingStream.zig`, `feed.zig` (the `Feed` union).

- `Pool.feed(now_us, cid, stream_id, offset, data, fin)` returns `ready` with the assembled stream, `waiting` with the slot holding it, or `refused`. Bytes go in at their stream offset with a bitset of which have arrived beside them and only the contiguous prefix is read, so a reordered or retransmitted frame is harmless and a gap holds the request back.
- `Pool.init(allocator, streams, stream_bytes)` sizes it from the server config (`max_pending_request_streams`, `max_request_stream_bytes`, raised to `MIN_STREAM_BYTES` 1024). Each worker owns one for its life beside its connection table (`WorkerState`). `streams` of 0 opens a pool that holds nothing and costs nothing. An allocation failure is `ZixHttp3_Pool_OutOfMemory`.
- `heldBy(cid)` counts the streams of one connection still being assembled, for the MAX_STREAMS credit.
- A slot is reclaimed once nothing has fed it for `STALE_US` (2 seconds). `open` prefers a free slot, then a stale one, then (only for a frame carrying a request head) a slot holding nothing usable, so orphan body fragments cannot lock the pool out.
- `PendingStream.replenishStreamData(window)` keeps the client's per-stream credit ahead of what it has sent (RFC 9000 4.2). Without it an upload larger than `flight.INITIAL_MAX_STREAM_DATA` (256 KiB) would stop halfway. `PendingStream.insert`, `complete`, and `clear` are public, `Pool.zig` calls them from its own file.
- `serve/respond.takeReadyRequest` is the policy on top: a request that arrived whole in one packet is served straight from the decrypted payload with no copy and no slot, anything else is held, and a held request is served the moment its stream ends. A body past `max_request_stream_bytes` is served cut, with the dropped bytes folded into `body_received` and `body_complete` forced false. A request head with no slot is answered 503.

---

## h3/response.zig and Framing.zig (live)

Serializes a full 1-RTT QUIC payload.

- `buildResponse(...)` assembles, in order: an optional ACK frame (`buildAck` / `buildAckRanges`), an optional HANDSHAKE_DONE (0x1e), an optional server control stream (stream ID 3) carrying the stream-type byte 0x00 plus an empty SETTINGS frame `{0x04, 0x00}`, an optional MAX_STREAMS (`buildMaxStreams`, type 0x12), an optional MAX_DATA (`buildMaxData`, type 0x10), then the request-stream content, and optionally an application CONNECTION_CLOSE (0x1d, H3_NO_ERROR = 0x0100). `Framing` says which of the one-shot and terminal frames a packet carries.
- `buildRequestStreamContent`: an HTTP/3 HEADERS frame (type 0x01) with a static-only QPACK prefix plus the indexed `:status` line (103/200/304/404/503 map to static indices, any other status is spelled out as a literal borrowing the `:status` name) and, when the handler set one, an indexed `content-encoding` line (static index 42 for br, 43 for gzip, nothing for identity), followed by a DATA frame (type 0x00) with the body, wrapped in a STREAM frame with FIN. `buildStreamPrefix` (the large-body path) takes the same `content_encoding`, so a resumed multi-packet body keeps its header. The engine emits the field but never compresses.

---

## h3/h3.zig and its records (deferred)

The full HTTP/3 framing and semantics (RFC 9114). Enums: `frame_type` (data 0x00, headers 0x01, cancel_push 0x03, settings 0x04, push_promise 0x05, goaway 0x07, max_push_id 0x0d), `request_state`, `message_kind`, `role`, `http3_error` (the 17 HTTP/3 error codes plus the grease range). Records: `ControlStream`, `Field`, `GoawayTracker`, `MaxPushIdTracker`.

The control-stream settings-first state machine (`ControlStream`, `ZixHttp3_ControlStream_MissingSettings`), the request frame-order state machine (`requestFrameTransition`), full message validation (`validateMessage`, `ZixHttp3_H3_MessageError`: lowercase names, pseudo-header ordering, mandatory / prohibited pseudo-headers, Content-Length vs DATA sum), GOAWAY / MAX_PUSH_ID monotonicity trackers (`ZixHttp3_GoawayTracker_IdError`, `ZixHttp3_MaxPushIdTracker_IdError`), and the stream type constants `CONTROL_STREAM`, `PUSH_STREAM`, `QPACK_ENCODER_STREAM`, `QPACK_DECODER_STREAM`. Implemented and unit-tested. The live request path decodes its own framing in `h3/request.zig`.

---

## serve/serve.zig and event.zig

One datagram through the engine, shared by every dispatch model.

```zig
pub const MAX_CONNECTIONS = 256;
pub const ConnTable = demux.Table(Connection, MAX_CONNECTIONS);

pub fn processDatagram(table, data, cid_len, max_datagram_size, initial_window_packets) Event
pub fn serveDatagram(handler, table, pool, replies, dg, tx, fd, config) void
pub fn sendSlotSize(config) usize        // largest datagram plus seal overhead, saturating
pub fn sendBufBytes(config) usize        // send_batch slots
pub fn openReassemblyPool(config) Error!reassembly.Pool   // ZixHttp3_Serve_OutOfMemory
pub fn openReplyPool(config) Error!ReplyPool               // ZixHttp3_Serve_OutOfMemory
pub fn streamWindow(config) u32          // max_streams, at most MAX_SEND_STREAMS
```

```
processDatagram:
    long header:
        unknown DCID on a client Initial -> new Connection (Initial keys from the DCID)
        other unknown DCID               -> dropped
        Initial   -> openInitial, insert CRYPTO frames into the CryptoStream
                     (a frame past 4096 stops the walk)
        Handshake -> openHandshake, the ServerHello has arrived
        both      -> ACK retires flight packets, CONNECTION_CLOSE drains,
                     the activity time is refreshed
    short header:
        find by DCID, openShort, copy the payload into the connection (capped)
    -> Event: ignored, demuxed, decrypt_failed, initial_opened (packet number),
       client_hello (length), parse_alert, handshake_opened, request_opened

serveDatagram:
    for each packet of the datagram (packet.firstPacketLen):
        event = processDatagram(...)
        client_hello    -> handshake.sendServerHello
        request_opened  -> respond.sendResponse
        log the event
    long header datagram -> handshake.resumeFlight
```

`sendSlotSize` uses `std.math.cast` and caps the size at `pump.MAX_SEND_DATAGRAM_SIZE`, so a large `max_datagram_size` cannot panic a 32-bit target.

---

## serve/handshake.zig

```zig
pub fn sendServerHello(table, replies, data, tx, fd, peer, config) void
pub fn sendWaiting(conn, tx, fd, peer) void
pub fn resumeFlight(table, data, tx, fd, peer) void
```

```
once per connection (a retransmitted Initial refreshes the peer and the activity time):
    SCID, server random, ephemeral key <- std.Io.randomSecure
        no entropy -> WARN "ServerHello skipped: no secure random", return
    our_scid aliased onto the connection in the table
    serverhello.buildServerHello -> tracked in HandshakeFlight
    Handshake keys on the connection
    flight.buildHandshakeFlight  -> split into CRYPTO frames, one Handshake packet each, tracked
    1-RTT keys from keyschedule.applicationKeys
    sendWaiting
        within the 3x budget -> sealed under the next packet number, queue now
        past it              -> keeps waiting
```

Without `config.tls` only the ServerHello goes out. `HANDSHAKE_DATAGRAM_BYTES` (1500) bounds each handshake datagram. `sendWaiting` sends every flight packet that waits: never sent, lost, or timed out. It runs from `resumeFlight` at the end of every long header datagram, after its ACKs are applied, and from `sweepMaintenance`. A Handshake packet that opens validates the address and lifts the budget. With no free `ReplyPool` slot a packet is sent once and not tracked.

---

## serve/respond.zig and ready.zig

```zig
pub fn takeReadyRequest(pool, now_us, cid, piece, held) Ready   // serve, hold, or overloaded
pub fn buildRequest(conn, ae_scratch, decoded) Request
pub fn sendResponse(handler, table, pool, replies, data, tx, fd, peer, config) void
```

```
sendResponse:
    maintenance.applyAcks, pump.resendReplies, maintenance.applyStreamCredit
    for each StreamPiece of the payload:
        takeReadyRequest -> Ready:
            serve  -> buildRequest, invokeHandler, writeAccessRecord
                      small response -> packStreamFrame into the coalesced packet
                      large response -> reserveSendStream (none free: 500, empty body)
                      static pin: released now, or moved onto the SendStream
            hold       -> MAX_STREAM_DATA credit for the held stream
            overloaded -> 503
    replenishBidiStreams, replenishMaxData (stream bytes of the packet)
    seal the coalesced packet (ACK, HANDSHAKE_DONE, SETTINGS, MAX_STREAMS, MAX_DATA, responses)
    pump.pumpStream for every active send stream
```

A packet carrying no request is still acknowledged, so the client stops retransmitting. The first packet of a connection carries HANDSHAKE_DONE and the control stream SETTINGS.

---

## serve/pump.zig

```zig
pub const MAX_SEND_DATAGRAM_SIZE: usize = 16 * 1024;
pub const COALESCE_PAYLOAD_MAX: usize = 1100;

pub fn pumpLimit(fc_limit, sent, congestion_window, bytes_in_flight, window_cap) usize
pub fn copyStreamSlice(prefix, body, off, dst) void
pub fn streamContentLen(status, content_encoding, body) usize
pub fn sealAndQueue(conn, tx, fd, peer, payload, retransmit) void
pub fn sealReply(conn, tx, fd, peer, payload) void
pub fn resendReplies(conn, tx, fd, peer) void
pub fn pumpStream(conn, stream, tx, fd, peer, ack_pending, max_streams_pending, ...) void
pub fn packStreamFrame(conn, tx, fd, peer, pbuf, plen, stream_id, content) void
```

- `pumpLimit`: the stream offset the pump may reach this round, the flow-control ceiling capped so the connection never holds more than a congestion window (RFC 9002 7) or `window_cap` in flight. Saturating arithmetic.
- `sealAndQueue`: seals a 1-RTT payload straight into the send batch slot, flushing first when the batch has no room. The packet number is committed only after a good seal. A connection whose packet number reached the u32 max sends nothing more: a wrapped number would reuse an AEAD nonce.
- `sealReply`: seals a coalesced packet and holds a copy of it in `ReplyPool` until it is acknowledged. A packet with only an ACK is not tracked, nothing would ever retire it. `resendReplies` sends every packet marked `lost` again under a new packet number (RFC 9000 13.3).
- `pumpStream`: sends as much of a large response stream as flow control and the congestion window allow, as STREAM frames across 1-RTT packets (RFC 9000 19.8). Flow control is charged against `high_water`, so a retransmission does not spend credit twice. The first packet of a call carries the pending ACK, MAX_STREAMS, and MAX_DATA.
- `packStreamFrame`: appends a small response STREAM frame with FIN to the coalesced packet, sealing it and starting a fresh one when the frame does not fit (`COALESCE_PAYLOAD_MAX`).

---

## serve/maintenance.zig

```zig
pub const MAINTENANCE_INTERVAL_US: u64 = 5_000;

pub fn applyAcks(conn, payload) void
pub fn applyStreamCredit(conn, payload) void
pub fn sweepMaintenance(table, tx, fd, config, now_us) void
```

- `applyAcks`: walks the payload for ACK frames and applies each through `Connection.onAckFrame`. A CONNECTION_CLOSE moves the connection to draining. A malformed frame stops the walk.
- `applyStreamCredit`: raises the client's MAX_DATA and MAX_STREAM_DATA limits, never lowers one. `sendResponse` pumps every active send stream after it, so a raised limit is used at once.
- `sweepMaintenance`: runs `onMaintenance` per connection, resends the lost coalesced packets and resumes the rewound streams after a PTO, sends a due handshake packet again (`flightDue`), and removes an idle or closed connection after `releaseAllStaticPins` and `releaseAllReplies`. The dispatch loops call it every `MAINTENANCE_INTERVAL_US`.

---

## dispatch/WorkerState.zig and WorkerCtx.zig

```zig
// WorkerState.zig: what one worker owns in every model
table: *serve.ConnTable,
pool: reassembly.Pool,
replies: ReplyPool,

pub fn open(config: Config) Error!Self   // ZixHttp3_WorkerState_OutOfMemory
pub fn close(self: *Self, config: Config) void   // pins back, pools and table freed

// WorkerCtx.zig: one SO_REUSEPORT worker of a group
config: Config,
fd: std.posix.socket_t,
worker_id: usize,
stop: *std.atomic.Value(bool),
failed: *std.atomic.Value(bool),

pub fn failSetup(self: *const Self) void   // set failed and stop
pub fn stopped(self: *const Self) bool
```

---

## dispatch/async.zig

```zig
pub fn run(handler: HandlerFn, config: Config) Error!void
```

```
Linux (batched):
    resolve, open the datagram socket          <- ResolveFailed, BindFailed
    WorkerState.open, RecvBatch, SendBatch     <- OutOfMemory
    SO_RCVTIMEO: IDLE_WAKE_MS (250) without a connection, BUSY_WAKE_MS (5) with one
    loop until config.io is canceled:
        recvmmsg -> serve.serveDatagram per datagram
        sweepMaintenance on its interval
        sendmmsg flush
    log the served count, WorkerState.close

other targets (fallback):
    resolve, bind a std.Io.net datagram socket <- ResolveFailed, BindFailed
    one datagram per receive, same serve and sweep steps
```

---

## dispatch/epoll.zig

```zig
pub fn run(handler: HandlerFn, config: Config) Error!void
pub fn serveWorker(handler: HandlerFn, ctx: WorkerCtx) void
```

```
run:
    workers = config.workers or the available CPU count
    bind every SO_REUSEPORT socket in worker order   <- ResolveFailed, ListenFailed
    reuseport_cbpf: attach CPU steering, WARN when refused
    spawn one thread per worker (worker_stack_size_bytes)   <- SpawnFailed
    join, SetupFailed when a worker failed

serveWorker:
    pin to the CPU slot, busy_poll_us, WorkerState.open, batches
    epoll_wait: IDLE_WAIT_MS (1000) without a connection, BUSY_WAIT_MS (5) with one
    drain to EAGAIN -> serve.serveDatagram, sendmmsg flush
    sweepMaintenance on its interval
    until the group stops, then log the served count and close the fd
```

`.URING` runs `serveWorker` on a worker whose ring cannot start.

---

## dispatch/uring.zig and UringTx.zig

```zig
pub fn run(handler: HandlerFn, config: Config) Error!void
```

```
run: same bind, steering, spawn, and join steps as .EPOLL

worker:
    pin to the CPU slot, ring of RING_ENTRIES (256)
    ring fails -> WARN "io_uring unavailable: worker N falls back to epoll",
                  epoll.serveWorker(handler, ctx)
    buffer ring available -> multishot recvmsg over RING_BUFS (256) buffers
    otherwise             -> RECV_SLOTS (192) one-shot recvmsg slots
    wait: submit_and_wait bounded by 1 s when the kernel has EXT_ARG
    per completion batch (CQE_BATCH): serve.serveDatagram, sweepMaintenance on its interval
    UringTx.submitAndSwap: send the active buffer as sendmsg SQEs
```

`UringTx` holds two `SendBatch` buffers (`bufs`, `inflight`, `cur`). One fills while the other's sendmsg SQEs are in flight, and a buffer is never reset while one of its sends is in flight. `TAGS` are the user_data of each buffer's send SQEs, above every recv slot index and below the multishot tag. When one wake fills a whole batch, `pump.sealAndQueue` flushes the active buffer with `sendmmsg` and resets it while earlier SQEs of that buffer can still be in flight, as in zix 0.5.x.

---

###### end of lld-http3
