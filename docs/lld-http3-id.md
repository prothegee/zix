# LLD: zix.Http3 (internal)

Detail implementasi internal server HTTP/3 (QUIC). Untuk desainnya lihat [`docs/hld-http3-id.md`](hld-http3-id.md), ADR-049, dan ADR-050.

Tree dipisah per layer: `quic/` adalah transport QUIC (crypto, packet, frame, flow, recovery, state koneksi), `h3/` adalah HTTP/3 (frame, QPACK, decode request, reassembly, framing response), `serve/` menjalankan satu datagram lewat engine untuk setiap model dispatch, dan `dispatch/` memuat tiga bentuk worker. Setiap modul deterministik dibuktikan byte-exact terhadap worked example RFC di test dalam filenya.

Record atau enum yang dipisah dari file namespace diletakkan di sebelahnya, dan file namespace me-re-export-nya (`packet.LongHeader` adalah `quic/LongHeader.zig`). Setiap modul yang bisa gagal memiliki `pub const Error`, bernama `ZixHttp3_<Module>_<Condition>`, dan pemanggil menerjemahkannya sekali ke set miliknya sendiri.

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

### Field dan konstruktor

```zig
config: Config,
handler: HandlerFn,

pub fn init(handler: HandlerFn, config: Config) Self   // menyimpan keduanya, tanpa error
pub fn deinit(self: *Self) void                        // no-op
pub fn run(self: *const Self) Error!void
```

`Server` adalah record biasa, bukan factory generic. File dispatch menerima handler saat runtime. `init` tidak bisa gagal, setiap pemeriksaan ada di `run()`.

### run()

```
port == 0                 -> ZixHttp3_Server_PortNotConfigured
tls == null               -> ZixHttp3_Server_TlsRequired
switch dispatch_model:
    .ASYNC                -> lolos di setiap target
    .EPOLL, .URING        -> di luar Linux: log, ZixHttp3_Server_DispatchModelUnsupported
    .IOCP, .KQUEUE        -> log, ZixHttp3_Server_DispatchModelUnsupported
gatePublicDir(config)     <- buka lalu tutup public_dir, petakan FileNotFound / NotDir / lainnya
owns_static = installStaticCache(config)
defer if owns_static: StaticCacheRegistry.shared.shutdown(io)
switch dispatch_model:
    .ASYNC -> dispatch/async.run(handler, config)
    .EPOLL -> dispatch/epoll.run(handler, config)
    .URING -> dispatch/uring.run(handler, config)
```

`installStaticCache` mengembalikan true hanya bila pemanggilan itu yang membangun tabel. `.DISABLED` (ttl 0), `.MISMATCHED` (server lain memasang setting berbeda), dan kegagalan install masing-masing menulis baris WARN dan membiarkan penyajian static mati. `.ALREADY_INSTALLED` memakai cache yang ada dan tidak memiliki shutdown-nya.

### Terjemahan error

| Error dispatch | Error server |
| :- | :- |
| `ZixHttp3_Async_ResolveFailed`, `ZixHttp3_Epoll_ResolveFailed`, `ZixHttp3_Uring_ResolveFailed` | `ZixHttp3_Server_ResolveFailed` |
| `ZixHttp3_Async_BindFailed` | `ZixHttp3_Server_BindFailed` |
| `ZixHttp3_Epoll_ListenFailed`, `ZixHttp3_Uring_ListenFailed` | `ZixHttp3_Server_ListenFailed` |
| `ZixHttp3_Async_OutOfMemory`, `ZixHttp3_Epoll_OutOfMemory`, `ZixHttp3_Uring_OutOfMemory` | `ZixHttp3_Server_OutOfMemory` |
| `ZixHttp3_Epoll_DispatchModelUnsupported`, `ZixHttp3_Uring_DispatchModelUnsupported` | `ZixHttp3_Server_DispatchModelUnsupported` |
| `ZixHttp3_Epoll_SpawnFailed`, `ZixHttp3_Uring_SpawnFailed` | `ZixHttp3_Server_SpawnFailed` |
| `ZixHttp3_Epoll_SetupFailed`, `ZixHttp3_Uring_SetupFailed` | `ZixHttp3_Server_SetupFailed` |

---

## Config.zig dan Http3.zig

`Config.zig` adalah record config server, diekspor sebagai `zix.Http3.ServerConfig`. Daftar field dan default-nya ada di HLD dan di [`docs/zix-config-id.md`](zix-config-id.md). `max_pending_request_streams` dan `max_request_stream_bytes` default ke `reassembly.DEFAULT_PENDING_STREAMS` (16) dan `reassembly.DEFAULT_STREAM_BYTES` (8192).

`Http3.zig` adalah namespace: permukaan server (`Server`, `HandlerFn`, `Request`, `Response`, `Context`, `ContentEncoding`, `ServerConfig`, `DispatchModel`, `Router`, `Route`, `pathParam`), 21 namespace primitive, dan `tls_key_schedule` / `tls_handshake` (re-export dari `tlz.key_schedule` dan `tlz.handshake`).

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
allocator: std.mem.Allocator,          // arena stack sebesar ARENA_BYTES (4096)
public_dir: []const u8 = "",
static_slot: ?u32 = null,              // pin yang dikembalikan ke engine
```

- `Request.bodyReceived()` dan `bodyComplete()` membaca dua field engine itu.
- `Response.send(body)` menyimpan body dan menyetel `sent`. Ia mengembalikan `void`: engine mem-frame response setelah handler kembali.
- `Context.withTimeout(ms)` dan `setTimeout(ms)` menyetel `deadline_ns` ke `clock.wallClockNs()` ditambah `ms`, saturating di u64 max. `withDeadline(ns)` menyetelnya langsung. `isExpired()` dan `timedOut()` membandingkannya dengan wall clock.
- `ContentEncoding` adalah `identity`, `gzip`, `br`. `h3/response.zig` me-re-export-nya sebagai `response.ContentEncoding`.
- `PathParam` adalah satu `:name` yang ditangkap beserta nilainya.

---

## handler.zig dan router.zig

```zig
pub const HandlerFn = *const fn (req: *const Request, res: *Response, ctx: *Context) anyerror!void;

pub inline fn invokeHandler(handler, req, res, stream_id, io, deadline_ns, public_dir) ?u32
```

`invokeHandler` membangun `Context` di arena stack baru sebesar `Context.ARENA_BYTES`, menjalankan handler, dan mengubah error menjadi satu 500 dengan body kosong saat `res.sent` false. Ia mengembalikan `ctx.static_slot` alih-alih melepasnya: pemanggilan handler berakhir jauh sebelum body static terkirim.

`Router(routes)` adalah factory comptime. `RouteKind` adalah `EXACT`, `PREFIX`, `PARAM`. `Route` adalah `path`, `handler`, `kind = .EXACT`.

```
dispatch(req, res, ctx):
    path = req.path sampai '?'
    EXACT: lookup StaticStringMap                    -> handler
    PARAM: route terdaftar pertama yang segmennya cocok, menangkap ke store
           threadlocal berukuran compile-time sebesar route PARAM terbesar -> handler
    PREFIX: prefix terdaftar terpanjang pada batas '/' -> handler
    tidak ada match: static.fallback(req, res, ctx, path) atau 404
```

`pathParam(name)` membaca store milik dispatch saat ini.

---

## static.zig

Fallback `public_dir` (ADR-064), dipanggil `Router.dispatch` setelah semua route meleset dan sebelum 404.

```zig
pub fn serve(req: *const Request, res: *Response, ctx: *Context, req_path: []const u8) bool
pub fn fallback(req: *const Request, res: *Response, ctx: *Context, path: []const u8) bool
pub fn releasePin(slot: ?u32) void
```

`serve` menolak `..`, path absolut, dan path kosong, meminta snapshot file yang sudah di-resolve ke cache bersama (`StaticCacheRegistry.shared.instance()`, `StaticCache.acquireMapped`), menegosiasi sibling `.br` atau `.gz` terhadap `accept_encoding`, menyetel content type dan coding, memanggil `res.send(snapshot)`, dan mencatat slot yang dipin ke `ctx.static_slot`. Ia mengembalikan false (sehingga router mengirim 404-nya) untuk path tidak aman, file tidak ada, file melewati `SNAPSHOT_MAX_BYTES`, tabel cache penuh, atau cache belum terpasang sama sekali. Clock cache adalah milidetik awake `std.Io.Clock` dan window-nya `StaticCacheRegistry.shared.ttl_ms`, seperti jalur static http1 dan http2.

Tidak ada jalur tanpa cache, karena tidak ada sumber body lain yang hidup lebih lama dari handler. `releasePin(slot)` adalah pasangan yang dipanggil engine saat body selesai dipakai (`StaticCache.releaseSlot`), dan ia menerima slot null sehingga pemanggil tidak perlu guard.

`serve/respond.zig` memiliki pin setelah handler dan melepasnya lewat jalur mana pun yang diambil response: langsung saat seluruh response muat satu paket (byte-nya sudah tersalin ke packet), langsung saat tidak ada slot send-stream yang bebas (body tidak akan pernah terkirim), atau dengan menyerahkannya ke `SendStream.static_slot` agar pump menahannya sampai range terakhir di-ack.

---

## clock.zig dan log.zig

- `clock.wallClockNs()`: wall time dalam nanodetik sejak Unix epoch, basis `Context.deadline_ns` (`RtlGetSystemTimePrecise` di Windows).
- `clock.nowUs()`: mikrodetik monotonik untuk sampel RTT dan deadline loss (performance counter di Windows). `recovery.nowUs` adalah fungsi ini.
- `log.logSystem(config, level, fmt, args)`: `logger.system(level, "http3", ...)` saat logger diset, selain itu `std.log` pada level yang sama.
- `log.writeAccessRecord(config, req, res, peer)`: satu `logger.access("http3", method, path, status, panjang body, host peer, "", "")` per request yang dilayani. Dilewati tanpa logger.

---

## quic/crypto.zig

Dasar kripto deterministik tumpukan QUIC (RFC 9001). Fungsi murni plus satu record akuntansi pemakaian, tanpa state koneksi. Record: `AesKeys`, `ChaChaKeys`, `InitialSecrets`, `RetryKeyNonce`, `KeyUsage`. Enum: `aead_id`, `key_action`.

- `initial_salt` (RFC 9001 5.2, nama dari standar dipertahankan) dan `initialSecrets(dcid)`: HKDF-Extract(salt, ikm=dcid), lalu `expandLabel` dengan `"client in"` / `"server in"` untuk memisahkan secret Initial client dan server.
- `expandLabel(out, secret, label, context)`: bentuk TLS 1.3 HKDF-Expand-Label (RFC 8446 7.1), prefix `"tls13 "` plus label.
- `AesKeys { key: [16]u8, iv: [12]u8, hp: [16]u8 }` dengan `fromSecret`: menurunkan packet key, IV, dan header-protection key lewat label `"quic key"` / `"quic iv"` / `"quic hp"` (RFC 9001 5.1). `ChaChaKeys` adalah saudara ChaCha20 yang lebih lebar (terimplementasi, belum diwire).
- `aeadNonce(iv, packet_number)`: XOR packet number ke byte rendah IV (RFC 9001 5.3).
- `headerMaskAes(hp, sample)`: mask header protection, AES-ECB(hp, sample) (RFC 9001 5.4.1). `headerMaskChaCha` adalah bentuk ChaCha20 (belum diwire).
- Ditunda tetapi teruji: `retryTag` / `retryKeyNonce` (integritas Retry, RFC 9001 5.8, `RETRY_SECRET`), `nextKeyUpdateSecret` (ratchet key, 6.1), `KeyUsage` dengan `confidentialityLimit` / `integrityLimit` (batas pemakaian AEAD, 6.6, `CONFIDENTIALITY_DISREGARDED`).
- Konstanta nilai: `HASH_LENGTH`, `RETRY_SECRET`, `CONFIDENTIALITY_DISREGARDED`.

Jalur live hanya AES-128-GCM.

---

## quic/varint.zig dan Varint.zig

Variable-length integer QUIC (RFC 9000 bagian 16). Dua bit teratas byte pertama memberi log basis-2 dari panjang (1 / 2 / 4 / 8 byte), sisanya nilai dalam network order.

- `Varint { value: u64, len: usize }`, `read(data)` mendekode (`ZixHttp3_Varint_Truncated` pada buffer pendek), `write(out, value)` mengenkode pada panjang minimal (`encodedLen` memilihnya), dengan bit prefix `0x00` / `0x40` / `0x80` / `0xc0`.

---

## quic/packet.zig, LongHeader.zig, ShortHeader.zig

Parsing long / short header dan packet number (RFC 9000 bagian 17).

- `parseLongHeader(data)`: memvalidasi bit Header Form, bit Fixed (WAJIB 1, selain itu harus dibuang), membaca version 4 byte, DCID dan SCID (masing-masing dibatasi 20), dan mengembalikan `LongHeader` dengan `packet_type` (0 = Initial, 2 = Handshake) plus `rest` sisanya. Error: `ZixHttp3_Packet_WrongHeaderForm`, `FixedBitZero`, `ConnectionIdTooLong`, `Truncated`.
- `firstPacketLen(data)`: panjang packet pertama di sebuah datagram (RFC 9000 12.2), dibaca dari field Length milik long header. Packet short header, dan packet yang tidak bisa di-parse, mengambil seluruh sisanya.
- `decodePacketNumber(largest_pn, truncated_pn, pn_nbits)`: rekonstruksi packet number RFC 9000 Appendix A.3. Menghitung `expected = largest_pn + 1`, jendela setengah di sekitarnya, dan kandidat `(expected & ~mask) | truncated_pn`, lalu menyesuaikan satu jendela bila kandidat jatuh di luar jendela setengah. Perbandingan jendela dilakukan di `i128` bertanda, bukan `u64`, sehingga packet number kecil tidak underflow.
- `packetNumberLength`, `ShortHeader`, dan `parseShortHeader` adalah referensi full-RFC (terimplementasi dan teruji). Jalur live mem-parse short header di dalam `protection.openShort`.

---

## quic/frame.zig, space.zig, frame_kind.zig, ParsedFrame.zig

Parsing frame transport QUIC (RFC 9000 bagian 12 / 19).

- `parseFrame(data)` membaca satu frame ke `ParsedFrame` (union `frame_kind.Frame` plus byte yang terpakai): `0x00` PADDING (menggabungkan deretan nol), `0x01` PING, `0x06` CRYPTO (offset + length + data), `0x07` NEW_TOKEN (divalidasi, tidak kosong), `0x08..0x0f` STREAM (skema bit-flag OFF / LEN / FIN). Frame type tak dikenal adalah `ZixHttp3_Frame_FrameEncodingError`.
- `space.Space` (initial / handshake / zero_rtt / one_rtt) dan `framePermittedIn` memodelkan matriks izin per-space RFC 9000 Tabel 3. Terimplementasi dan teruji, belum ditegakkan di jalur serve.

File ini hanya frame transport QUIC. ACK ada di `flow.zig`, frame close di `close.zig`, frame HTTP/3 di `h3/`.

---

## quic/flow.zig, FlowLimit.zig, AckRange.zig, Ack.zig

Flow control, ACK, dan validasi path (RFC 9000 4 / 19.3 / 19.17).

- `FlowLimit { limit, used }`: `consume(end)` mengembalikan `ZixHttp3_FlowLimit_FlowControlError` melewati limit, `advertise(new_limit)` hanya pernah menaikkan.
- `parseAck(data, ack_delay_exponent)`: mem-parse ACK tipe 0x02 / 0x03 (0x03 membawa hitungan ECN) ke `Ack`, menyelesaikan encoding range relatif (smallest = largest - range, next largest = previous smallest - gap - 2) menjadi `AckRange` absolut inklusif, dan mendekode delay dengan ack-delay exponent. ACK dengan lebih dari 16 range menyimpan 16 terbesar: range yang lebih lama diperiksa, dikonsumsi, dan dibuang, dan packet-nya dihitung sebagai belum di-ack.
- `parsePathData` / `pathValidates`: echo PATH_CHALLENGE / PATH_RESPONSE (terimplementasi, belum didorong jalur migration).

Frame MAX_DATA (0x10) / MAX_STREAM_DATA (0x11) yang masuk (grant client untuk balasan server) diterapkan di `serve/maintenance.zig` (`applyStreamCredit`). Grant keluar (server menggulir maju budget handshake sekali-pakainya sendiri) ada di `Connection.zig`: `replenishBidiStreams` untuk kredit jumlah stream MAX_STREAMS dan `replenishMaxData` untuk kredit byte MAX_DATA, disuplai `h3/request.zig` (`streamBytes`) dan dienkode `h3/response.zig` (`buildMaxStreams` / `buildMaxData`). Grant per-stream adalah `PendingStream.replenishStreamData`, dienkode `buildMaxStreamData` (0x11) dan dikirim saat request masih tiba: tidak ada yang lain yang bisa membawanya, karena request yang ditahan belum punya balasan.

---

## quic/stream.zig dan record-nya (ditunda)

Namespace stream ID dan state machine send / receive (RFC 9000 2 / 3 / 5.1.1), plus pool connection ID dengan `active_connection_id_limit`. Enum: `stream_type`, `send_state`, `send_event`, `recv_state`, `recv_event`. Record: `NewConnId`, `ConnIdPool`.

- `streamType(id)` dari `id & 0x03`: client_bidi (0), server_bidi (1), client_uni (2), server_uni (3).
- `sendTransition` / `recvTransition`: state machine Gambar 2 / Gambar 3 sebagai fungsi transisi murni (hasil `null` berarti event ilegal).
- `parseNewConnectionId` mewajibkan CID utuh dan reset token 16 byte (`ZixHttp3_Stream_Truncated` selain itu). `ConnIdPool.onNewConnectionId` mengembalikan `ZixHttp3_ConnIdPool_ConnectionIdLimitError` melewati limit.

Terimplementasi dan teruji-unit, belum diwire ke jalur serve (engine tidak bermigrasi atau mengumpulkan CID). NEW_CONNECTION_ID dilewati saat mem-parse request.

---

## quic/close.zig dan record-nya

Connection close, stateless reset, dan anti-amplification (RFC 9000 19.19 / 10.2 / 10.3 / 8.1). Record: `ConnClose`, `AntiAmplification`. Enum: `close_state`, `close_event`.

- `parseConnectionClose`: tipe `0x1c` (QUIC, membawa field Frame Type) atau `0x1d` (aplikasi, tanpa Frame Type), ke `ConnClose`.
- `CloseState` (open / closing / draining / closed) dan `closeTransition(state, event)`: state machine terminasi RFC 9000 10.2. `maySendInState` false untuk draining.
- `AntiAmplification { received, sent, validated }`: `maySend(bytes)` adalah `validated or sent + bytes <= 3 * received`, cap 3x sebelum validasi alamat (RFC 9000 8.1). `initialDatagramValid(size)` menegakkan lantai 1200 byte untuk Initial client.
- `isStatelessReset` membandingkan token dalam waktu konstan (RFC 9000 10.3.1). `resetSizeAllowed` adalah penjaga amplifikasinya.

---

## quic/keyschedule.zig, HandshakeKeys.zig, AppKeys.zig

Key schedule handshake QUIC (pohon secret RFC 8446 7.1 + label quic RFC 9001 5.1). Memakai ulang `tlz.key_schedule` (`Transcript`, `HkdfSha256`, `deriveSecret`) untuk mesin TLS 1.3, lalu menambahkan derivasi key per-level QUIC di atasnya lewat `crypto.AesKeys.fromSecret`.

- `handshakeKeys(shared, transcript_hash)`: `early = Extract(0, 0)`, `derived = deriveSecret(early, "derived", "")`, `handshake_secret = Extract(derived, shared)`, lalu traffic secret `"s hs traffic"` / `"c hs traffic"`, mengembalikan `HandshakeKeys { server, client, handshake_secret, server_traffic, client_traffic }`.
- `applicationKeys(handshake_secret, transcript_through_finished)`: master secret 1-RTT dan application secret `"s ap traffic"` / `"c ap traffic"`, mengembalikan `AppKeys { server, client }`.

---

## quic/quic_tls.zig dan record-nya

Sambungan antara handshake TLS 1.3 dan QUIC (RFC 9001 bagian 4): pesan handshake menumpang CRYPTO frame, bukan TLS record. Record: `CryptoStream`, `InitialKeys`, `ZeroRttPolicy`. Enum: `endpoint`.

- `CryptoStream { buf: [4096]u8, present: [4096]bool }`: merakit ulang CRYPTO frame berdasarkan offset, idempoten pada overlap / duplikat. `insert(offset: u64, data) Error!void` tidak menulis apa pun dan mengembalikan `ZixHttp3_CryptoStream_CryptoBufferExceeded` (RFC 9000 7.5) saat frame berakhir melewati buffer. `readableLen` dan `readable` memberi prefix kontigu. Ini live (stream level Initial tinggal di `Connection`).
- `quicKey`, `clientInitialSecret`, `tlsVersionAcceptable` (`TLS_1_3`), `InitialKeys` (tracker discard key Initial 4.9.1), dan `ZeroRttPolicy` (`DEFAULT_ZERO_RTT` menolak 0-RTT) terimplementasi dan teruji tetapi belum menjadi gate jalur serve.

---

## quic/serverhello.zig, ServerHello.zig, ServerInitial.zig

Pembuatan ServerHello, awal jalur kirim server.

- `buildServerHello(...)`: dari ClientHello terparse, jalankan sisi server X25519 ECDHE, `tlz.handshake.negotiate` + `serializeServerHello`, lalu bungkus ServerHello dalam CRYPTO frame pada offset 0. Memperbarui transcript dengan ClientHello + ServerHello dan menurunkan Handshake key lewat `keyschedule.handshakeKeys`. Mengembalikan `ServerHello`: frame, shared secret ECDHE, Handshake key, dan transcript. Menangani jalur X25519 yang umum. Engine memakai yang ini, karena packet yang dikirim ulang butuh frame-nya, bukan byte yang sudah di-seal.
- `buildServerHelloInitial(...)`: `buildServerHello`, lalu `protection.sealInitial` dengan packet number 0. Mengembalikan `ServerInitial`: byte packet dan state handshake yang sama.

---

## quic/flight.zig

Flight TLS level Handshake milik server.

- `encodeTransportParams(...)`: transport parameter QUIC (RFC 9000 18.2): `original_destination_connection_id` (0x00) dan `initial_source_connection_id` (0x0f) membawa DCID pertama client dan SCID server byte-exact, plus `max_idle_timeout` (0x01), `initial_max_data` (0x04, `INITIAL_MAX_DATA` 1 MiB), tiga `initial_max_stream_data_*` (0x05 / 0x06 / 0x07, `INITIAL_MAX_STREAM_DATA` 256 KiB), dan `initial_max_streams_bidi` / `_uni` (0x08 / 0x09).
- `buildEncryptedExtensions(...)`: EncryptedExtensions dengan ekstensi ALPN `h3` dan ekstensi `quic_transport_parameters` (0x0039), dibangun manual di sini karena QUIC butuh keduanya.
- `buildHandshakeFlight(...)`: EncryptedExtensions + `tlz.certificate.buildCertificateChain` + `buildCertificateVerify` + `buildFinished`, masing-masing diumpankan ke transcript, ditulis berurutan ke `out`. Pemanggil memecah dan men-seal-nya. Flight yang melewati `out` mengembalikan null sebelum ada tulisan, `MAX_FLIGHT_BYTES` (10 KiB) memuat setiap rantai yang diterima `tlz`.

---

## quic/transport_params.zig dan TransportParams.zig

Parsing transport parameter client (RFC 9000 18). Server harus menghormati limit yang diiklankan client sebelum mengirim.

- `parse(ext_body)` menelusuri entri ber-frame varint (id, length, value) ke `TransportParams` dengan empat yang dibutuhkan jalur response: `initial_max_data` (0x04), `initial_max_stream_data_bidi_local` (0x05, limit balasan server pada stream request bidi yang dibuka client), `ack_delay_exponent` (0x0a, default 3, di-clamp 0..20), dan `max_udp_payload_size` (0x03, dilantai `MIN_UDP_PAYLOAD_SIZE` 1200, default `DEFAULT_MAX_UDP_PAYLOAD_SIZE`). Parameter lain dilewati.
- `fromClientHello(client_hello)` menemukan ekstensi `EXTENSION_TYPE` (0x0039) dengan menelusuri struktur ClientHello.

---

## quic/protection.zig dan Opened.zig

Melepas / memasang header protection dan AEAD, pasangan invers di sekitar packet number (RFC 9001 5.3 / 5.4). AES-128-GCM sepanjang jalur.

Open (terima):

- `openInitial` (packet_type 0), `openHandshake` (packet_type 2), `openShort` (1-RTT). Masing-masing mengambil sampel 16 byte ciphertext pada `pn_offset + 4`, menghitung mask dengan `crypto.headerMaskAes`, membuka mask byte pertama (4 bit rendah untuk long header, 5 bit rendah untuk short header) dan byte packet number, membangun nonce, dan mendekripsi AEAD dengan header yang belum diproteksi sebagai associated data, mengembalikan `Opened { packet_number, payload }`. `openShort` merekonstruksi packet number dengan `packet.decodePacketNumber` bila `largest_pn` dilacak.
- Error parse long header mempertahankan kondisinya: `ZixHttp3_Protection_WrongHeaderForm`, `FixedBitZero`, `ConnectionIdTooLong`, `Truncated`. AEAD gagal adalah `ZixHttp3_Protection_Decrypt`.

Seal (kirim):

- `sealInitial`, `sealHandshake`, `sealShort`: memeriksa ukuran `out` lebih dulu, lalu membangun header, mengambil sampel dan mask, dan mengenkripsi AEAD. `out` yang terlalu kecil adalah `ZixHttp3_Protection_Truncated` tanpa ada yang ditulis. `SHORT_SEAL_OVERHEAD_MAX` membatasi overhead 1-RTT (`1 + 20 + 4 + TAG_LEN`).

---

## quic/recovery.zig, RttEstimator.zig, CongestionController.zig

Loss detection dan congestion control sisi pengirim (RFC 9002). Mikrodetik dan byte integer sepanjang jalur, sehingga setiap nilai eksak.

- `RttEstimator.onSample`: EWMA RFC 9002 5.1..5.3 (`smoothed = (7*smoothed + adjusted)/8`, `rttvar = (3*rttvar + |smoothed - adjusted|)/4`), dengan penyesuaian ack delay. Nilai awal `INITIAL_RTT_US`.
- `packetLost`: hilang saat `largest_acked - packet_number >= PACKET_THRESHOLD` (3) atau waktu sejak dikirim melewati `lossTimeThreshold` (`9/8 * max(smoothed, latest)`, dilantai `GRANULARITY_US`).
- `computePto` (`smoothed + max(4*rttvar, granularity) + max_ack_delay`, default `DEFAULT_MAX_ACK_DELAY_US`) dan `ptoWithBackoff` (`base << backoff`, dibatasi `Connection.MAX_PTO_BACKOFF`, backoff 64x).
- `CongestionController` (NewReno): `congestion_window` mulai di `max(initial window config, 2 * max_datagram_size)`, `onAckedBytes` menumbuhkannya (slow start menambah byte yang di-ack, congestion avoidance menambah `mds * acked / cwnd`), `onCongestionEvent` memotongnya separuh ke `ssthresh`, `onPersistentCongestion` menciutkannya ke minimum (`PERSISTENT_CONGESTION_THRESHOLD`). Window membatasi `pumpStream` terhadap `bytes_in_flight`.

---

## quic/demux.zig dan ConnId.zig

Koneksi QUIC di-key oleh Destination Connection ID, bukan oleh socket.

- `ConnId { bytes: [20]u8, len: u8 }` dengan `fromSlice` (memotong ke 20) dan `eql`.
- `Table(T, capacity)`: penyimpanan berkapasitas tetap (tanpa alokasi, mengembalikan null saat penuh) dengan indeks hash open-addressing tertanam (load factor 0.5, `SLOT_CAPACITY` bucket, Wyhash, penghapusan tombstone) untuk find O(1), sehingga demux per-packet tidak berbiaya scan linear. `put` menyisipkan, `find` mencari, `addAlias` menambah key kedua yang menunjuk slot yang ada (dipakai untuk meng-alias SCID server ke koneksi setelah ServerHello), `remove` menombstone setiap bucket yang menunjuk slot itu. Probe berhenti setelah satu putaran, sehingga pada indeks penuh `put` mengembalikan null dan `addAlias` tidak menambah apa pun.
- Instance produksi: `serve.ConnTable = demux.Table(Connection, MAX_CONNECTIONS)` (256), satu per worker, dialokasikan di heap. Koneksi baru dibuat saat packet Initial long header (packet_type 0) tiba untuk DCID yang tidak dikenal.

`.ASYNC` menjalankan satu worker yang memiliki seluruh tabel, jadi migrasi koneksi (perubahan 4-tuple) hanyalah peer address baru pada CID yang ada, tanpa routing antar-core.

---

## quic/Connection.zig dan record-nya

`Connection` mengikat antar-layer: key Initial, stream reassembly CRYPTO, RTT estimator dan congestion controller, budget anti-amplification dan state close, serta control stream HTTP/3. Ukurannya tetap (tanpa heap per-packet), disimpan di dalam slot CID table. Record: `SendStream`, `SentRange`, `SentRangeInfo`, `ReplyPool`, `HandshakeFlight`, `AckTracker`, `Maintenance`.

Fase handshake dilacak oleh flag yang diset di jalur kirim (di `serve/handshake.zig`) alih-alih satu enum: `server_hello_sent`, `handshake_ready` (Handshake key diturunkan), `app_ready` (key 1-RTT diturunkan), lalu `close_state`.

Field dan method kunci:

- `dcid`, `our_scid`, `peer_scid`, `peer_addr` (ditimpa per datagram yang diterima, sehingga perubahan 4-tuple secara transparan mengarahkan ulang pengiriman), `initial_client` / `initial_server`, `hs_keys`, `app_keys`, `handshake_transcript`.
- `AckTracker { largest_pn, received_mask: u64 }`: bitmask bergeser 64-bit dari packet number yang diterima (bit 0 = terbesar), sehingga server memancarkan range ACK yang jujur.
- `SendStream` (sampai `MAX_SEND_STREAMS` = 128 per koneksi): body response yang di-stream lintas packet (`stream_id`, `status`, `body`, `content_encoding`, `content_len`, `sent`, `high_water`, `stream_limit`, `unacked`, `static_slot`). Prefix dibangun ulang per packet, jadi `content_encoding` disimpan agar header `content-encoding` konsisten pada body yang dilanjutkan. `static_slot` adalah pin cache static yang menopang `body` saat response datang dari `public_dir`.
- `releaseStaticPin(stream)` / `releaseAllStaticPins()`: mengembalikan pin cache stream yang selesai agar entry bisa kedaluwarsa. Yang pertama idempoten dengan mengosongkan slot, karena stream bisa selesai lewat lebih dari satu jalur. Keduanya hanya dipanggil saat stream terbukti selesai dipakai: `onAckFrame` saat stream selesai, idle sweep saat koneksi hilang, dan `WorkerState.close` saat worker berhenti.
- Ring `SentRange` (`MAX_SENT_RANGES` = 128 entri): log loss detection. Satu entri adalah range stream (`SentRangeInfo`), atau packet terkoalesi dengan salinannya di `ReplyPool` (`reply_slot`). `hasRangeRoom` memindahkan cursor ke slot bebas, dan pump berhenti saat tidak ada: range yang tertimpa tidak akan pernah bisa dikirim ulang. `recordSentRange` tetap mengeluarkan entri yang terpaksa ditimpa dari `bytes_in_flight` dan `unacked` stream pemiliknya.
- `ReplyPool` (`DEFAULT_SLOTS` = 1024 per worker, masing-masing `COALESCE_PAYLOAD_MAX` byte): salinan packet terkoalesi dan packet handshake yang belum di-ack. Body kecil bisa berada di scratch handler yang ditimpa request berikutnya, jadi payload-nya disalin. Slab hanya disentuh saat dipakai. Tanpa slot bebas packet tetap dikirim, hanya saja kehilangannya tidak diperbaiki.
- `HandshakeFlight` (`MAX_PACKETS` = 13 record `FlightPacket`): ServerHello dan packet Handshake yang belum dimiliki client. Packet berstatus `waiting` sampai dikirim, dan lagi begitu hilang. `onAck` membuang yang sudah sampai dan memberi sampel RTT, `onTimer` menandai packet yang didahului ACK, atau semuanya setelah Probe Timeout dengan backoff, dan `onRepeatedHello` menandai semuanya saat client mengulang ClientHello (RFC 9002 6.2.3). Packet yang dikirim ulang memakai packet number baru.
- `onHandshakeAck`, `flightDue`, `endFlight`: sisi koneksinya. Packet 1-RTT pertama yang berhasil dibuka mengakhiri flight, karena key-nya butuh seluruh flight.
- `sendStreams()`: bagian `send_streams` yang mungkin memuat stream aktif (`send_streams_end`), jadi koneksi yang hanya berisi response kecil tidak menelusuri apa pun.
- `replenishBidiStreams(highest_bidi_id, window, assembling)`: kredit MAX_STREAMS bergulir. `window` adalah `serve.streamWindow(config)`: `max_streams` dibatasi `MAX_SEND_STREAMS`. Stream yang masih dijawab (`SendStream` aktif) atau dirakit (`assembling`) menahan kreditnya, jadi grant adalah stream yang selesai ditambah `window`. Ia mengembalikan nilai kumulatif baru begitu minimal separuh window bisa diberikan (selain itu `null`). `bidiCreditLow` adalah pemeriksaan murah di depannya.
- `replenishMaxData(bytes_received, window)`: kredit MAX_DATA bergulir, kembaran byte dari kredit jumlah stream di atas. Mengakumulasi byte payload STREAM yang dibawa tiap packet dan, begitu konsumsi melewati separuh window saat ini, menaikkan grant kumulatif ke `consumed + window` dan mengembalikan nilai baru (selain itu `null`). Byte yang dikirim ulang bisa terhitung dua kali, yang hanya memberi kredit lebih awal.
- `onAckFrame(ack, now_us)`: mengambil sampel RTT dari packet yang cocok dengan `ack.largest`, menyelesaikan range yang di-ack, mengkreditkan `cc.onAckedBytes`, mereset backoff PTO, dan menyatakan loss untuk range lebih awal yang masih outstanding (`recovery.packetLost`), me-rewind stream tersebut dan memanggil `cc.onCongestionEvent()` sekali per ACK bila ada loss.
- `onMaintenance(now_us, max_idle_us)`: mengembalikan `Maintenance`. Pada Probe Timeout ia menyatakan range outstanding hilang dan me-rewind stream untuk retransmisi (packet terkoalesi ditandai `lost`), tetapi TIDAK memotong congestion window (PTO bukan sinyal kongesti, RFC 9002 6.2). Loss tidak pernah mengevict koneksi. Ia melaporkan idle hanya pada kesenyapan idle-timeout atau state close `draining` / `closed`.
- `sendDatagramSize(config_max, ceiling)`: yang terkecil dari config, `max_udp_payload_size` client, dan ceiling, minimal 1200.

---

## h3/qpack/qpack.zig dan record-nya (live, static-only)

Field line static table QPACK (RFC 9204). Field section static-only memakai prefix Required-Insert-Count-0 / Base-0 (dua byte nol). Record: `IntResult`, `Field`, `StreamRegistry`, `IndexedFieldLine`, `LiteralNameRef`.

- `decodePrefixedInt` / `encodePrefixedInt`: integer ber-prefix RFC 7541 5.1 yang dipakai setiap representasi. Lebih dari 9 byte kelanjutan adalah `ZixHttp3_Qpack_IntegerOverflow`.
- `STATIC_TABLE`: 44 entri awal (indeks 0..43) RFC 9204 Appendix A, mencakup pseudo-header plus field umum (`:method` GET/POST/dll di 17..21, `:status` 200/304/404/503 di 25..28, `:path` di 1, `:authority` di 0), dan entri negosiasi konten yang dipakai jalur serve: `accept-encoding` (indeks 31, input request) dan `content-encoding` br / gzip (indeks 42 / 43, output response).
- `decodeIndexedFieldLine` (RFC 9204 4.5.2) dan `decodeLiteralNameRef` (4.5.4) untuk decode, `encodeStaticIndexedFieldLine` untuk encode.
- `StreamRegistry`: pemeriksaan paling banyak satu encoder / decoder stream (`ENCODER_STREAM_TYPE`, `DECODER_STREAM_TYPE`, terimplementasi, belum ditegakkan).

---

## h3/qpack/qpack_dynamic.zig dan record-nya (ditunda)

Dynamic table dan instruksi decoder stream (RFC 9204 3.2 / 4.4). Record: `DynEntry`, `DynamicTable`. Enum: `decoder_instruction`, `qpack_error`.

`DynamicTable` (append-with-eviction, `ENTRY_OVERHEAD` 32 byte per entry, `setCapacity`, paling banyak 64 entry: insert melewatinya adalah `ZixHttp3_DynamicTable_EncoderStreamError`, dan `evictOldest` pada tabel kosong tidak melakukan apa-apa), transform Required-Insert-Count / Base, dan instruksi Section Acknowledgment / Stream Cancellation / Insert Count Increment, plus kode error QPACK. Terimplementasi penuh dan teruji-unit, belum diwire: tidak ada config dynamic-capacity non-zero, jadi jalur live static-only.

---

## h3/qpack/huffman.zig (live)

Decoder Huffman RFC 7541 Appendix B yang dipakai bersama QPACK dan HPACK, untuk string literal (`:path` request datang ter-Huffman-encode).

- `decode(out, input)`: menelusuri bitstream MSB-first, memancarkan simbol begitu bit terkumpul cocok dengan kode sepanjang itu. Tabel kode 256 simbol di-bucket dan diurutkan berdasarkan panjang bit dalam blok comptime, sehingga decode hanya memindai bucket untuk panjang bit saat ini. Padding akhir paling banyak 7 bit, semuanya satu (RFC 7541 5.2), selain itu hasilnya null. Null juga pada overflow output atau kode yang tak terselesaikan lewat 30 bit. `serve/respond.buildRequest` memanggilnya ke scratch path milik koneksi saat request membawa flag Huffman.

---

## h3/request.zig dan record-nya (live)

Mendekode request dari payload 1-RTT yang sudah didekripsi. Record: `DecodedRequest`, `StreamRequest`, `StreamPiece`, `ParsedStream`, `StreamFrame`, `FrameWalk`.

- `parseRequests(payload, out)`: memindai frame STREAM bidi yang dibuka client (`stream.id & 0x03 == 0`), mendekode masing-masing sesuai urutan datang sampai `MAX_REQUESTS_PER_PACKET` (96). `parseRequest` mengembalikan yang pertama. `parseStreamFrame` mengembalikan null pada buffer kosong atau frame yang bukan STREAM.
- `decodeRequestStream` menelusuri frame HTTP/3 di dalam data stream untuk HEADERS frame pertama (tipe 0x01), dan `decodeHeaders` meng-QPACK-decode field section-nya, membaca prefix RIC / Base lalu indexed atau literal-name-ref field line. Ia menangkap `:method`, `:path`, dan `accept-encoding`, berhenti begitu ketiganya didapat.
- Penelusuran berlanjut melewati HEADERS untuk DATA frame (tipe 0x00) yang membawa body request. Yang pertama disimpan sebagai `body` (slice ke payload, tanpa salinan) dan semuanya dihitung ke `body_received`, sehingga body yang terpecah lintas frame diantar sebagian dan dilaporkan pendek alih-alih terpotong diam-diam. DATA sebelum HEADERS ditolak (H3_FRAME_UNEXPECTED), field section di akhir mengakhiri penelusuran, dan frame cacat atau terpotong setelah HEADERS juga mengakhirinya.
- Panjang frame dari peer adalah u64 yang dibandingkan dengan byte sisa sebelum cast apa pun, sehingga panjang melewati 4 GiB tidak bisa mem-panic target 32-bit.
- `FrameWalk` adalah penelusuran itu, dibagi agar kedua decode sepakat soal apa itu frame dan kapan sebuah frame melewati byte yang tiba. `decodeAssembledRequest(stream_data, ended)` adalah decode kedua: diberi buffer milik pemanggil, ia memindahkan setiap payload DATA ke belakang payload sebelumnya sehingga body yang ditulis sebagai beberapa DATA frame menjadi satu slice.
- `DecodedRequest { method, path, path_huffman, accept_encoding, accept_encoding_huffman, body, body_received, body_complete }` membawa flag Huffman lewat, diperluas nanti oleh `serve/respond.buildRequest`, yang memetakan seluruh set ke `Request` milik handler.
- `body_complete` diputuskan dalam dua bagian: `decodeRequestStream` menjamin frame terbaca utuh dan `body` memuat setiap byte yang dihitung, dan pemanggil menambahkan apa yang hanya diketahui frame STREAM, bit FIN pada offset 0 (`ParsedStream` membawa keduanya).
- `parseStreamPieces(payload, out)` adalah yang ditelusuri jalur serve: setiap frame STREAM bidi client sebagai `StreamPiece` dengan offset, bit FIN, byte mentahnya, dan request terdekode bila byte-nya memulai stream. `decodeStreamRequest(stream_data, ended)` mendekode byte stream dari satu packet atau byte yang dirakit lintas packet.

---

## h3/reassembly/ (live)

Menahan request yang belum selesai dikirim client. Client dengan body umumnya menulis HEADERS frame di satu packet dan DATA frame di packet berikutnya, jadi menjawab head-nya berarti menjalankan handler dengan body kosong. File: `reassembly.zig` (namespace dan konstanta), `Pool.zig`, `PendingStream.zig`, `feed.zig` (union `Feed`).

- `Pool.feed(now_us, cid, stream_id, offset, data, fin)` mengembalikan `ready` dengan stream yang dirakit, `waiting` dengan slot yang menahannya, atau `refused`. Byte masuk pada offset stream-nya dengan bitset byte mana yang tiba di sebelahnya dan hanya prefix kontigu yang dibaca, sehingga frame yang datang tidak berurutan atau terkirim ulang tidak berbahaya dan celah menahan request.
- `Pool.init(allocator, streams, stream_bytes)` memberi ukuran dari config server (`max_pending_request_streams`, `max_request_stream_bytes`, dinaikkan ke `MIN_STREAM_BYTES` 1024). Tiap worker memiliki satu pool sepanjang hidupnya di sebelah tabel koneksinya (`WorkerState`). `streams` bernilai 0 membuka pool yang tidak menahan apa pun dan tidak berbiaya. Kegagalan alokasi adalah `ZixHttp3_Pool_OutOfMemory`.
- `heldBy(cid)` menghitung stream satu koneksi yang masih dirakit, untuk kredit MAX_STREAMS.
- Slot direklamasi begitu tidak ada yang memberinya makan selama `STALE_US` (2 detik). `open` mengutamakan slot bebas, lalu slot kedaluwarsa, lalu (hanya untuk frame yang membawa head request) slot yang tidak menahan apa pun yang terpakai, sehingga pecahan body yatim tidak bisa mengunci pool.
- `PendingStream.replenishStreamData(window)` menjaga kredit per-stream client tetap di depan yang sudah dikirimnya (RFC 9000 4.2). Tanpa itu upload lebih besar dari `flight.INITIAL_MAX_STREAM_DATA` (256 KiB) akan berhenti di tengah. `PendingStream.insert`, `complete`, dan `clear` public, `Pool.zig` memanggilnya dari filenya sendiri.
- `serve/respond.takeReadyRequest` adalah kebijakan di atasnya: request yang tiba utuh dalam satu packet dilayani langsung dari payload yang didekripsi tanpa salinan dan tanpa slot, selain itu ditahan, dan request yang ditahan dilayani begitu stream-nya berakhir. Body melewati `max_request_stream_bytes` dilayani terpotong, dengan byte yang dibuang dilipat ke `body_received` dan `body_complete` dipaksa false. Head request tanpa slot dijawab 503.

---

## h3/response.zig dan Framing.zig (live)

Menyerialkan satu payload QUIC 1-RTT penuh.

- `buildResponse(...)` merakit, berurutan: ACK frame opsional (`buildAck` / `buildAckRanges`), HANDSHAKE_DONE opsional (0x1e), control stream server opsional (stream ID 3) yang membawa byte stream-type 0x00 plus SETTINGS frame kosong `{0x04, 0x00}`, MAX_STREAMS opsional (`buildMaxStreams`, tipe 0x12), MAX_DATA opsional (`buildMaxData`, tipe 0x10), lalu konten request stream, dan opsional CONNECTION_CLOSE aplikasi (0x1d, H3_NO_ERROR = 0x0100). `Framing` menyatakan frame mana yang dibawa sebuah packet, sekali-pakai dan terminal.
- `buildRequestStreamContent`: HEADERS frame HTTP/3 (tipe 0x01) dengan prefix QPACK static-only plus indexed `:status` line (103/200/304/404/503 memetakan ke indeks static, status lain ditulis sebagai literal yang meminjam nama `:status`) dan, saat handler menyetelnya, indexed `content-encoding` line (indeks static 42 untuk br, 43 untuk gzip, tidak ada untuk identity), diikuti DATA frame (tipe 0x00) dengan body, dibungkus frame STREAM dengan FIN. `buildStreamPrefix` (jalur body besar) menerima `content_encoding` yang sama, sehingga body multi-packet yang dilanjutkan tetap menjaga header-nya. Engine memancarkan field-nya tetapi tidak pernah mengompresi.

---

## h3/h3.zig dan record-nya (ditunda)

Framing dan semantik HTTP/3 penuh (RFC 9114). Enum: `frame_type` (data 0x00, headers 0x01, cancel_push 0x03, settings 0x04, push_promise 0x05, goaway 0x07, max_push_id 0x0d), `request_state`, `message_kind`, `role`, `http3_error` (17 kode error HTTP/3 plus rentang grease). Record: `ControlStream`, `Field`, `GoawayTracker`, `MaxPushIdTracker`.

State machine settings-first control stream (`ControlStream`, `ZixHttp3_ControlStream_MissingSettings`), state machine urutan frame request (`requestFrameTransition`), validasi pesan penuh (`validateMessage`, `ZixHttp3_H3_MessageError`: nama huruf kecil, urutan pseudo-header, pseudo-header wajib / terlarang, Content-Length vs jumlah DATA), tracker monotonisitas GOAWAY / MAX_PUSH_ID (`ZixHttp3_GoawayTracker_IdError`, `ZixHttp3_MaxPushIdTracker_IdError`), dan konstanta stream type `CONTROL_STREAM`, `PUSH_STREAM`, `QPACK_ENCODER_STREAM`, `QPACK_DECODER_STREAM`. Terimplementasi dan teruji-unit. Jalur request live mendekode framing-nya sendiri di `h3/request.zig`.

---

## serve/serve.zig dan event.zig

Satu datagram lewat engine, dipakai bersama setiap model dispatch.

```zig
pub const MAX_CONNECTIONS = 256;
pub const ConnTable = demux.Table(Connection, MAX_CONNECTIONS);

pub fn processDatagram(table, data, cid_len, max_datagram_size, initial_window_packets) Event
pub fn serveDatagram(handler, table, pool, replies, dg, tx, fd, config) void
pub fn sendSlotSize(config) usize        // datagram terbesar plus overhead seal, saturating
pub fn sendBufBytes(config) usize        // slot send_batch
pub fn openReassemblyPool(config) Error!reassembly.Pool   // ZixHttp3_Serve_OutOfMemory
pub fn openReplyPool(config) Error!ReplyPool               // ZixHttp3_Serve_OutOfMemory
pub fn streamWindow(config) u32          // max_streams, at most MAX_SEND_STREAMS
```

```
processDatagram:
    long header:
        DCID tak dikenal pada Initial client -> Connection baru (Initial key dari DCID)
        DCID tak dikenal lainnya            -> di-drop
        Initial   -> openInitial, sisipkan CRYPTO frame ke CryptoStream
                     (frame melewati 4096 menghentikan walk)
        Handshake -> openHandshake, ServerHello sudah sampai
        keduanya  -> ACK menyelesaikan packet flight, CONNECTION_CLOSE ke draining,
                     waktu aktivitas disegarkan
    short header:
        cari berdasarkan DCID, openShort, salin payload ke koneksi (di-cap)
    -> Event: ignored, demuxed, decrypt_failed, initial_opened (packet number),
       client_hello (panjang), parse_alert, handshake_opened, request_opened

serveDatagram:
    untuk setiap packet di datagram (packet.firstPacketLen):
        event = processDatagram(...)
        client_hello    -> handshake.sendServerHello
        request_opened  -> respond.sendResponse
        log event
    datagram long header -> handshake.resumeFlight
```

`sendSlotSize` memakai `std.math.cast` dan membatasi ukuran di `pump.MAX_SEND_DATAGRAM_SIZE`, sehingga `max_datagram_size` besar tidak bisa mem-panic target 32-bit.

---

## serve/handshake.zig

```zig
pub fn sendServerHello(table, replies, data, tx, fd, peer, config) void
pub fn sendWaiting(conn, tx, fd, peer) void
pub fn resumeFlight(table, data, tx, fd, peer) void
```

```
sekali per koneksi (Initial yang dikirim ulang menyegarkan peer dan waktu aktivitas):
    SCID, server random, ephemeral key <- std.Io.randomSecure
        tanpa entropy -> WARN "ServerHello skipped: no secure random", return
    our_scid di-alias ke koneksi di tabel
    serverhello.buildServerHello -> dilacak di HandshakeFlight
    Handshake key pada koneksi
    flight.buildHandshakeFlight  -> dipecah ke CRYPTO frame, satu packet Handshake per frame, dilacak
    key 1-RTT dari keyschedule.applicationKeys
    sendWaiting
        di dalam budget 3x -> di-seal dengan packet number berikutnya, queue sekarang
        melewatinya        -> tetap menunggu
```

Tanpa `config.tls` hanya ServerHello yang keluar. `HANDSHAKE_DATAGRAM_BYTES` (1500) membatasi setiap datagram handshake. `sendWaiting` mengirim setiap packet flight yang menunggu: belum pernah dikirim, hilang, atau timeout. Ia berjalan dari `resumeFlight` di akhir setiap datagram long header, setelah ACK di dalamnya diterapkan, dan dari `sweepMaintenance`. Packet Handshake yang berhasil dibuka memvalidasi alamat dan mengangkat budget itu. Tanpa slot `ReplyPool` yang bebas, packet dikirim sekali dan tidak dilacak.

---

## serve/respond.zig dan ready.zig

```zig
pub fn takeReadyRequest(pool, now_us, cid, piece, held) Ready   // serve, hold, atau overloaded
pub fn buildRequest(conn, ae_scratch, decoded) Request
pub fn sendResponse(handler, table, pool, replies, data, tx, fd, peer, config) void
```

```
sendResponse:
    maintenance.applyAcks, pump.resendReplies, maintenance.applyStreamCredit
    untuk setiap StreamPiece dari payload:
        takeReadyRequest -> Ready:
            serve      -> buildRequest, invokeHandler, writeAccessRecord
                          response kecil -> packStreamFrame ke packet terkoalesi
                          response besar -> reserveSendStream (tidak ada slot: 500, body kosong)
                          pin static: dilepas sekarang, atau dipindah ke SendStream
            hold       -> kredit MAX_STREAM_DATA untuk stream yang ditahan
            overloaded -> 503
    replenishBidiStreams, replenishMaxData (byte stream packet itu)
    seal packet terkoalesi (ACK, HANDSHAKE_DONE, SETTINGS, MAX_STREAMS, MAX_DATA, response)
    pump.pumpStream untuk setiap send stream aktif
```

Packet yang tidak membawa request tetap di-ack, sehingga client berhenti mengirim ulang. Packet pertama sebuah koneksi membawa HANDSHAKE_DONE dan SETTINGS control stream.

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

- `pumpLimit`: offset stream yang boleh dicapai pump pada ronde ini, ceiling flow-control di-cap agar koneksi tidak pernah menahan lebih dari satu congestion window (RFC 9002 7) atau `window_cap` in-flight. Aritmetika saturating.
- `sealAndQueue`: men-seal payload 1-RTT langsung ke slot batch send, flush dulu saat batch tidak punya ruang. Packet number di-commit hanya setelah seal berhasil. Koneksi yang packet number-nya mencapai u32 max tidak mengirim apa pun lagi: nomor yang membungkus akan memakai ulang nonce AEAD.
- `sealReply`: men-seal packet terkoalesi dan menahan salinannya di `ReplyPool` sampai di-ack. Packet yang hanya berisi ACK tidak dilacak, karena tidak ada yang akan menyelesaikannya. `resendReplies` mengirim lagi setiap packet yang ditandai `lost` dengan packet number baru (RFC 9000 13.3).
- `pumpStream`: mengirim sebanyak mungkin dari stream response besar sesuai flow control dan congestion window, sebagai frame STREAM lintas packet 1-RTT (RFC 9000 19.8). Flow control dibebankan ke `high_water`, sehingga retransmisi tidak memakai kredit dua kali. Packet pertama dalam satu pemanggilan membawa ACK, MAX_STREAMS, dan MAX_DATA yang tertunda.
- `packStreamFrame`: menambahkan frame STREAM response kecil dengan FIN ke packet terkoalesi, men-seal-nya dan memulai packet baru saat frame tidak muat (`COALESCE_PAYLOAD_MAX`).

---

## serve/maintenance.zig

```zig
pub const MAINTENANCE_INTERVAL_US: u64 = 5_000;

pub fn applyAcks(conn, payload) void
pub fn applyStreamCredit(conn, payload) void
pub fn sweepMaintenance(table, tx, fd, config, now_us) void
```

- `applyAcks`: menelusuri payload untuk ACK frame dan menerapkan masing-masing lewat `Connection.onAckFrame`. CONNECTION_CLOSE memindahkan koneksi ke draining. Frame cacat menghentikan penelusuran.
- `applyStreamCredit`: menaikkan limit MAX_DATA dan MAX_STREAM_DATA client, tidak pernah menurunkannya. `sendResponse` mem-pump setiap send stream aktif setelahnya, jadi limit yang naik langsung terpakai.
- `sweepMaintenance`: menjalankan `onMaintenance` per koneksi, mengirim ulang packet terkoalesi yang hilang dan melanjutkan stream yang di-rewind setelah PTO, mengirim ulang packet handshake yang jatuh tempo (`flightDue`), dan menghapus koneksi idle atau tertutup setelah `releaseAllStaticPins` dan `releaseAllReplies`. Loop dispatch memanggilnya setiap `MAINTENANCE_INTERVAL_US`.

---

## dispatch/WorkerState.zig dan WorkerCtx.zig

```zig
// WorkerState.zig: yang dimiliki satu worker di setiap model
table: *serve.ConnTable,
pool: reassembly.Pool,
replies: ReplyPool,

pub fn open(config: Config) Error!Self   // ZixHttp3_WorkerState_OutOfMemory
pub fn close(self: *Self, config: Config) void   // pin dikembalikan, pool dan tabel dibebaskan

// WorkerCtx.zig: satu worker SO_REUSEPORT dari sebuah grup
config: Config,
fd: std.posix.socket_t,
worker_id: usize,
stop: *std.atomic.Value(bool),
failed: *std.atomic.Value(bool),

pub fn failSetup(self: *const Self) void   // set failed dan stop
pub fn stopped(self: *const Self) bool
```

---

## dispatch/async.zig

```zig
pub fn run(handler: HandlerFn, config: Config) Error!void
```

```
Linux (ter-batch):
    resolve, buka socket datagram             <- ResolveFailed, BindFailed
    WorkerState.open, RecvBatch, SendBatch    <- OutOfMemory
    SO_RCVTIMEO: IDLE_WAKE_MS (250) tanpa koneksi, BUSY_WAKE_MS (5) dengan koneksi
    loop sampai config.io di-cancel:
        recvmmsg -> serve.serveDatagram per datagram
        sweepMaintenance pada intervalnya
        flush sendmmsg
    log hitungan yang dilayani, WorkerState.close

target lain (fallback):
    resolve, bind socket datagram std.Io.net  <- ResolveFailed, BindFailed
    satu datagram per receive, langkah serve dan sweep yang sama
```

---

## dispatch/epoll.zig

```zig
pub fn run(handler: HandlerFn, config: Config) Error!void
pub fn serveWorker(handler: HandlerFn, ctx: WorkerCtx) void
```

```
run:
    workers = config.workers atau jumlah CPU tersedia
    bind setiap socket SO_REUSEPORT dalam urutan worker   <- ResolveFailed, ListenFailed
    reuseport_cbpf: pasang steering CPU, WARN saat ditolak
    spawn satu thread per worker (worker_stack_size_bytes)   <- SpawnFailed
    join, SetupFailed saat ada worker yang gagal

serveWorker:
    pin ke slot CPU, busy_poll_us, WorkerState.open, batch
    epoll_wait: IDLE_WAIT_MS (1000) tanpa koneksi, BUSY_WAIT_MS (5) dengan koneksi
    kuras sampai EAGAIN -> serve.serveDatagram, flush sendmmsg
    sweepMaintenance pada intervalnya
    sampai grup berhenti, lalu log hitungan dan tutup fd
```

`.URING` menjalankan `serveWorker` pada worker yang ring-nya tidak bisa start.

---

## dispatch/uring.zig dan UringTx.zig

```zig
pub fn run(handler: HandlerFn, config: Config) Error!void
```

```
run: langkah bind, steering, spawn, dan join yang sama dengan .EPOLL

worker:
    pin ke slot CPU, ring sebesar RING_ENTRIES (256)
    ring gagal -> WARN "io_uring unavailable: worker N falls back to epoll",
                  epoll.serveWorker(handler, ctx)
    buffer ring tersedia -> multishot recvmsg atas RING_BUFS (256) buffer
    selain itu           -> RECV_SLOTS (192) slot recvmsg one-shot
    wait: submit_and_wait dibatasi 1 s saat kernel punya EXT_ARG
    per batch completion (CQE_BATCH): serve.serveDatagram, sweepMaintenance pada intervalnya
    UringTx.submitAndSwap: kirim buffer aktif sebagai SQE sendmsg
```

`UringTx` memegang dua buffer `SendBatch` (`bufs`, `inflight`, `cur`). Satu terisi saat SQE sendmsg buffer lain masih in-flight, dan sebuah buffer tidak pernah di-reset selama salah satu send-nya in-flight. `TAGS` adalah user_data SQE send setiap buffer, di atas setiap indeks slot recv dan di bawah tag multishot. Saat satu wake memenuhi satu batch penuh, `pump.sealAndQueue` mem-flush buffer aktif dengan `sendmmsg` dan me-reset-nya sementara SQE buffer itu yang lebih awal bisa masih in-flight, seperti di zix 0.5.x.

---

###### end of lld-http3
