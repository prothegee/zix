# HLD: zix.Http3

Server HTTP/3 (RFC 9114) pure-Zig di atas QUIC (RFC 9000 / 9001 / 9002), dibangun di atas substrat datagram `zix.Udp` (`src/zix/udp/datagram/`). TLS 1.3 wajib: QUIC tidak punya mode cleartext. Packet protection dan derivasi key memakai `std.crypto`, pesan TLS 1.3 dan key schedule datang dari paket `tlz`.

Tidak ada client HTTP/3 di zix.

---

## Status

Server terimplementasi di zix 0.6.x pada `.ASYNC`, `.EPOLL`, dan `.URING`. Tidak ada client HTTP/3. Lihat ADR-049 dan ADR-050 untuk dasar keputusan desain awal.

---

## Tujuan

- Satu keluarga engine yang konsisten: `Router` comptime yang sama, enum `DispatchModel` yang sama, dan `tlz.Context` yang sama seperti `zix.Http1` / `zix.Http2`.
- Pure-Zig dari RFC: transport QUIC, packet protection, glue handshake TLS 1.3, dan kompresi header QPACK semuanya ditulis dari spesifikasi dan dibuktikan byte-exact terhadap worked example RFC di dalam file.
- Server adalah produknya, primitive diekspos: building block QUIC / TLS / QPACK level rendah bersifat public sehingga sebuah peer (test harness, client di masa depan) dapat membangun sisi lain dari wire, mencerminkan cara `zix.Http2` mengekspos primitive frame / HPACK-nya.
- Eksplisit bukan implisit: setiap perilaku disebutkan dalam konfigurasi, `dispatch_model` wajib tanpa default.
- `.ASYNC` di semua platform, `.EPOLL` dan `.URING` di Linux. `run()` menolak model yang tidak bisa dijalankan target dengan `ZixHttp3_Server_DispatchModelUnsupported`, sebelum ada yang di-bind.
- `io: std.Io` adalah field config, sehingga `run()` tidak menerima argumen.
- Pemisahan tanggung jawab: `src/zix/udp/http3/` berada di atas `src/zix/udp/datagram/` (socket datagram raw dan batch-nya) dan memakai ulang `tlz` untuk builder pesan TLS 1.3 dan key schedule.

---

## Runtime Model

### Handshake (jalur kirim server)

QUIC membawa handshake TLS 1.3 di dalam CRYPTO frame, bukan TLS record: packet protection QUIC menggantikan record protection TLS (RFC 9001 bagian 4).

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

Setiap record atau enum yang dipisah dari file namespace primitive diletakkan di sebelahnya (`quic/LongHeader.zig` di sebelah `quic/packet.zig`), dan file namespace me-re-export-nya, sehingga `zix.Http3.packet.LongHeader` tetap resolve. Daftar file lengkap ada di [`docs/lld-http3-id.md`](lld-http3-id.md).

Export dari `src/zix/lib.zig`:

```zig
pub const Http3 = @import("udp/http3/Http3.zig");
```

---

## Public API

Akses via `const zix = @import("zix");`

| Symbol | Tipe | Deskripsi |
| :- | :- | :- |
| `zix.Http3.Server` | struct | `init(handler, config)`, lalu `run()` dan `deinit()`. Field: `config`, `handler` |
| `zix.Http3.HandlerFn` | fn type | `*const fn (req: *const Request, res: *Response, ctx: *Context) anyerror!void` |
| `zix.Http3.Request` | struct | Request terdekode: `method`, `path`, `authority`, `body`, `body_received`, `body_complete`, `accept_encoding`, plus `bodyReceived()` / `bodyComplete()` |
| `zix.Http3.Response` | struct | Response yang diisi handler: `status`, `body`, `content_type`, `content_encoding`, `sent`, plus `setStatus`, `send`, `setContentEncoding` |
| `zix.Http3.Context` | struct | Context per-request: `stream_id` (QUIC tidak punya fd per-request), `deadline_ns`, `io`, `allocator` (arena stack 4 KiB, `Context.ARENA_BYTES`), `public_dir`, `static_slot`. Method: `withTimeout`, `setTimeout`, `withDeadline`, `isExpired`, `timedOut` |
| `zix.Http3.ContentEncoding` | enum | `identity` / `gzip` / `br`, coding yang dipilih handler untuk `res.body` |
| `zix.Http3.ServerConfig` | struct | Record `Config.zig`, lihat ServerConfig di bawah |
| `zix.Http3.DispatchModel` | enum(u8) | Enum model bersama: `ASYNC=0`, `EPOLL=1`, `URING=2`, `IOCP=3`, `KQUEUE=4`. HTTP/3 menjalankan `ASYNC`, `EPOLL`, dan `URING` |
| `zix.Http3.Router(routes)` | generic fn | Tabel route comptime, mencerminkan `zix.Http1` / `zix.Http2` |
| `zix.Http3.Route` | struct | `path`, `handler`, `kind` (`EXACT` / `PARAM` / `PREFIX`) |
| `zix.Http3.pathParam(name)` | fn | Ambil segmen `:name` yang ditangkap route PARAM |

Namespace primitive level rendah, diekspos agar sebuah peer dapat membangun sisi lain dari wire: `crypto`, `protection`, `keyschedule`, `qpack`, `huffman`, `packet`, `varint`, `frame`, `quic_tls`, `serverhello`, `flight`, `transport_params`, `h3`, `flow`, `close`, `recovery`, `demux`, `stream`, `request`, `reassembly`, `response`, plus `tls_key_schedule` dan `tls_handshake` (modul `tlz.key_schedule` dan `tlz.handshake`). Nama fungsi dan tipe tidak berubah dari zix 0.5.x. Konstanta nilai kini memakai SCREAM_CASE, set error mengikuti Penanganan Error di bawah, dan perubahan signature terdaftar di changelog.

### Method Server

| Method | Deskripsi |
| :- | :- |
| `init(handler, config)` | Menyimpan handler dan config. Tanpa validasi, tanpa error. |
| `run()` | Memvalidasi dulu (`ZixHttp3_Server_PortNotConfigured` pada port nol, `ZixHttp3_Server_TlsRequired` pada TLS context null, `ZixHttp3_Server_DispatchModelUnsupported` untuk model yang tidak bisa dijalankan target, `ZixHttp3_Server_PublicDir*` untuk `public_dir` yang tidak bisa dimasuki), memasang static cache saat `public_dir` diisi, lalu bind dan serve pada model di `config.dispatch_model`. Blok sampai worker berhenti. |
| `deinit()` | No-op. `run()` melepas setiap resource worker saat kembali. |

---

## ServerConfig

```zig
// Config.zig, diekspor sebagai zix.Http3.ServerConfig
io: std.Io,                             // milik caller, harus hidup lebih lama dari server
allocator: std.mem.Allocator,           // general-purpose (mis. std.heap.smp_allocator)
ip: []const u8,                         // alamat bind
port: u16,                              // port bind, harus non-zero
dispatch_model: DispatchModel,          // wajib, tanpa default (ADR-050)
workers: usize = 0,                     // .EPOLL dan .URING: 0 = satu worker per CPU
worker_stack_size_bytes: usize = 512 * 1024, // stack thread worker .EPOLL dan .URING
busy_poll_us: u32 = 0,                  // window spin SO_BUSY_POLL (0 = tidak diset)
reuseport_cbpf: bool = false,           // steer berdasarkan CPU penerima, biarkan false untuk QUIC
recv_batch: usize = 32,                 // datagram per panggilan recvmmsg
send_batch: usize = 32,                 // packet digabung per flush sendmmsg
max_recv_buf: usize = 1500,             // buffer receive per datagram, MTU Ethernet umum
socket_rcvbuf: usize = 4 * 1024 * 1024, // SO_RCVBUF yang diminta (kernel clamp)
socket_sndbuf: usize = 4 * 1024 * 1024, // SO_SNDBUF yang diminta (kernel clamp)
gso_enabled: bool = true,               // UDP GSO saat kirim, diprobe saat worker mulai
cid_len: u8 = 8,                        // panjang connection ID terbitan server (RFC 9000 5.1)
max_idle_ms: u32 = 30000,               // idle timeout (RFC 9000 10.1)
max_streams: u32 = 128,                 // request stream konkuren (RFC 9000 4.6)
max_datagram_size: u64 = 1200,          // target datagram 1-RTT (di-clamp peer dan 16 KiB)
max_stream_chunk: usize = 0,            // cap payload STREAM per packet, 0 = turunkan
max_inflight_packets: usize = 128,      // ceiling congestion-window dan kedalaman loss ring
initial_window_packets: usize = 32,     // congestion window awal dalam packet
max_pending_request_streams: usize = 16, // request yang dirakit satu worker sekaligus
max_request_stream_bytes: usize = 8192, // request terbesar yang bisa diberikan utuh ke handler
tls: ?*tlz.Context = null,              // TLS 1.3 context, wajib, null ditolak saat run
logger: ?*Logger = null,                // baris lifecycle dan access record saat diset
handler_timeout_ms: u32 = 0,            // mengisi Context.deadline_ns, 0 = tanpa deadline
public_dir: []const u8 = "",            // root file static, "" mematikan penyajian static
public_dir_cache_ttl_ms: u32 = 0,       // 0 juga mematikan penyajian static di sini
public_dir_cache_max_entries: u32 = 256, // slot cache static
```

`io`, `allocator`, `ip`, `port`, dan `dispatch_model` wajib (tanpa default). `tls` default `null` tetapi ditolak di `run()`: server QUIC harus menyajikan sertifikat TLS 1.3. `DispatchModel` adalah enum model bersama (`src/zix/shared/dispatch.zig`), bukan didefinisikan di sini. Detail field per model dispatch ada di [`docs/zix-config-id.md`](zix-config-id.md).

`reuseport_cbpf` (ADR-061) tetap tersedia tetapi biarkan `false`: steering CPU per-paket merusak flow affinity QUIC (paket sebuah koneksi mendarat di worker tanpa state-nya), terukur sebagai penurunan throughput berat dengan nol request gagal. Engine TCP adalah kasus nilai untuk field ini, bukan `zix.Http3`.

---

## Router / Route

Router-nya berbentuk sama seperti `zix.Http1` / `zix.Http2`: sebuah tabel comptime yang di-dispatch pada path request terdekode.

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
| `EXACT` (default) | Seluruh path sama dengan route | `std.StaticStringMap`, O(1) |
| `PARAM` | Segmen `:name` menangkap, segmen lain harus cocok | match pertama terdaftar menang, dibaca dengan `pathParam("name")` |
| `PREFIX` | Prefix terdaftar terpanjang pada batas `/` | match terpanjang menang |

Query string di-strip sebelum matching (matching melihat path sampai `?`), handler tetap menerima path penuh. Penyimpanan path param diberi ukuran saat compile dari route PARAM dengan `:param` terbanyak. Path yang tidak cocok mencoba fallback static di bawah, lalu mengembalikan `404 Not Found`. `Routes.dispatch` sendiri adalah `HandlerFn`, jadi langsung terpasang ke `Server.init`. Satu handler tunggal juga bekerja (tanpa router).

---

## Penyajian File Static

`public_dir` (ADR-064) menyajikan route yang tidak cocok sebagai file sebelum 404, dengan `..` ditolak. `run()` memeriksa direktori lebih dulu dan mengembalikan `ZixHttp3_Server_PublicDirNotFound`, `ZixHttp3_Server_PublicDirNotADirectory`, atau `ZixHttp3_Server_PublicDirUnreadable` saat direktori tidak bisa dimasuki.

**Engine ini berbeda dari kedua lainnya, dan perbedaannya bukan optimisasi.** Pada `zix.Http1` dan `zix.Http2` response ditulis di dalam pemanggilan handler, jadi body bisa datang dari descriptor yang hanya terbuka selama pemanggilan itu. Di sini tidak bisa: `Response` adalah pemegang nilai, dan body yang terlalu besar untuk satu paket diparkir di slot send-stream, difragmentasi pump ke banyak paket, ditahan sampai setiap range di-ack, lalu di-rewind dan dikirim ulang saat loss atau probe timeout. Body harus berupa memori stabil yang bisa dibaca acak dan hidup lebih lama dari handler.

Jadi body datang dari snapshot yang dipegang cache, dan pin cache ditahan sepanjang response, bukan sepanjang pemanggilan handler. Cache-nya adalah cache proses-wide `utils/static` (`StaticCacheRegistry`), dipakai bersama engine HTTP lain dalam proses. Dua konsekuensi mengikuti:

- **`public_dir_cache_ttl_ms = 0` mematikan penyajian static sepenuhnya di engine ini**, bukan sekadar cache-nya, karena tidak ada sumber body lain yang aman. `run()` menulis baris WARN saat `public_dir` diisi tanpa itu, dan router jatuh ke 404.
- File yang lebih besar dari `SNAPSHOT_MAX_BYTES` (8 MiB) tidak disajikan, dan tabel cache yang penuh tidak menyajikan file sama sekali alih-alih menyajikan yang tidak aman.

```mermaid
flowchart TD
    A["router: tidak ada route cocok"] --> B{"ctx.public_dir diisi?"}
    B -->|tidak| Z["404 Not Found"]
    B -->|ya| C{"cache terpasang?"}
    C -->|tidak, ttl 0| Z
    C -->|ya| D["resolve, negosiasi, pin slot"]
    D -->|miss| Z
    D -->|hit| E["res.send(snapshot), ctx.static_slot = slot"]
    E --> F{"response muat satu paket?"}
    F -->|ya| G["body sudah tersalin, lepas pin sekarang"]
    F -->|tidak| H["parkir di slot send-stream, tahan pin"]
    H --> I["pump membaca snapshot per paket dan per retransmisi"]
    I --> J["dilepas saat ack lengkap, saat idle, atau saat worker berhenti"]
```

Pin dilepas di tempat hidup sebuah body berakhir: saat range terakhir di-ack (`Connection.onAckFrame`), saat koneksi menjadi idle (`serve/maintenance.zig`), dan saat worker berhenti (worker mengembalikan setiap pin yang masih dipegang koneksinya). Melewatkan salah satunya akan memin entry cache seumur hidup proses.

Server yang memasang cache mematikannya saat `run()` kembali. Server yang menemukan cache sudah terpasang menyerahkannya ke pemiliknya.

**Mapping file sempat dibangun lalu ditolak di sini.** Menulis ulang file di tempat, yang persis dilakukan saat menyalin build baru menimpa file yang disajikan, mengubah byte di bawah mapping yang masih dibaca sebuah response, dan file yang menyusut akan fault melewati ujungnya sendiri lalu membawa serta prosesnya. Rename atomik aman, penulisan ulang di tempat tidak, dan server yang bisa dibuat crash hanya dengan menyalin file ke `public_dir`-nya sendiri bukan trade yang bisa diterima. Snapshot tidak bisa diubah di bawah sebuah response. Lihat ADR-064 untuk pengukurannya.

Range (RFC 7233) tidak disajikan di engine ini: response static selalu file utuh dengan 200.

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
pub fn send(self: *Self, body: []const u8) void            // menyimpan body, set sent
pub fn setContentEncoding(self: *Self, encoding: ContentEncoding) void
```

Slice request menunjuk ke buffer dekode per-connection engine dan hanya valid selama pemanggilan handler. Pada jalur serve `method`, `path`, `accept_encoding`, dan `body` diisi dari wire (`authority` tetap default). `body` membawa body request, `bodyReceived()` menghitung byte body yang tiba, dan `bodyComplete()` menyatakan apakah handler sedang memegang semuanya.

Request dengan body jarang tiba dalam satu paket (client umumnya menulis HEADERS frame dan DATA frame secara terpisah), jadi engine menahan request seperti itu sampai client mengakhiri stream-nya lalu menjalankan handler sekali, dengan body utuh: lihat `h3/reassembly/` di LLD. `max_request_stream_bytes` menentukan sebesar apa body itu boleh, jadi deployment yang menerima upload besar mengaturnya sendiri alih-alih terikat batas bawaan. Melewatinya, body diantar terpotong, dihitung apa adanya, dan dilaporkan false, tidak pernah sebagai fragment yang terbaca utuh. Ketika seluruh `max_pending_request_streams` slot milik worker sedang sibuk dengan request yang masih tiba, request baru dijawab 503: tidak ada handler yang dijalankan atas body yang engine tahu belum lengkap.

Body response disalin ke jalur kirim setelah handler kembali, jadi boleh menunjuk ke memori milik handler atau memori static (lihat scratch threadlocal dan `big_body` process-lifetime di contoh). `content_type` adalah bagian dari API handler tetapi jalur response hanya meng-QPACK-encode `:status` dan, bila handler mengisinya, `content-encoding`.

### Kebijakan error handler

Handler mengembalikan `anyerror!void`. `handler.invokeHandler` menyelesaikan handler yang error sebagai satu auto-500, tetapi hanya bila handler belum menulis apa pun (`Response.sent`), sehingga response yang memang sengaja dikirim tidak pernah ditimpa:

| Kondisi | Yang dilakukan engine |
| :- | :- |
| error dikembalikan dan `!res.sent` | Mengisi `res.status = 500` dan mengosongkan `res.body`, lalu jalur kirim biasa yang membawanya |
| error dikembalikan setelah `res.send(...)` | Tidak ada, response yang dibangun handler dikirim apa adanya |

Penyelesaian di sini adalah pengisian struct, bukan penulisan ke socket, dan itu yang memisahkan engine ini dari engine TCP:

- Body auto-500 kosong. `zix.Http1` dan `zix.Http2` menulis body `text/plain` berisi `Internal Server Error`, engine ini hanya mengirim status.
- Tidak ada kasus send yang gagal. `res.send` hanya mengisi struct dan mengembalikan `void`, jadi handler tidak bisa gagal mengirim seperti `try res.send(...)` pada engine TCP, dan setiap error yang sampai ke `invokeHandler` ditentukan murni oleh `res.sent`.

Satu `500` lain datang dari engine sendiri, bukan dari handler yang error: body yang terlalu besar untuk satu paket butuh send-stream slot, dan saat koneksi tidak punya slot bebas, request dijawab `500` dengan body kosong (dipak seperti response kecil). Ada 128 slot per koneksi (`Connection.MAX_SEND_STREAMS`, tetap, bukan field config), dan client tidak pernah diberi request konkuren lebih dari itu: `max_streams` di atas 128 dibatasi, dan stream yang masih dijawab menahan kreditnya. Jadi client yang mematuhi MAX_STREAMS tidak menemui `500` ini.

---

## Dispatch Model

| Model | Worker | Platform |
| :- | :- | :- |
| `.ASYNC` | satu worker di thread pemanggil, satu CID table untuk setiap connection | semua platform |
| `.EPOLL` | worker `SO_REUSEPORT` per core dengan readiness epoll | Linux |
| `.URING` | worker `SO_REUSEPORT` per core dengan loop completion io_uring | Linux |
| `.IOCP`, `.KQUEUE` | ditolak dengan `ZixHttp3_Server_DispatchModelUnsupported` | tidak didukung `zix.Http3` |

### ASYNC

Satu worker memiliki seluruh CID table, jadi perubahan 4-tuple client (connection migration) hanyalah peer address baru pada connection ID yang sama. Migration-safe. `workers` diabaikan.

- Di Linux worker menerima dengan `recvmmsg` dan mengirim dengan `sendmmsg`. Socket bangun setiap 250 ms tanpa connection dan setiap 5 ms dengan connection, sehingga PTO resend, idle sweep, dan cancel `config.io` terlihat tanpa datagram.
- Di target lain worker menjalankan loop portabel di `std.Io.net` (satu datagram per receive).
- Kegagalan bind atau alokasi kembali dari `run()` sebagai `ZixHttp3_Server_ResolveFailed`, `ZixHttp3_Server_BindFailed`, atau `ZixHttp3_Server_OutOfMemory`. Cancel `config.io` mengakhiri loop.

### EPOLL

Tiap worker memiliki socket datagram, CID table, reassembly pool, serta batch receive / send sendiri, tanpa locking antar-worker di hot path. Worker dipin ke slot CPU-nya.

- Semua socket bind di `run()` dalam urutan worker sebelum worker mana pun mulai, sehingga kegagalan bind kembali dari `run()` sebagai `ZixHttp3_Server_ListenFailed`.
- Loop menguras sampai EAGAIN. Tanpa connection ia menunggu 1000 ms, dengan connection ia bangun pada interval maintenance, sehingga flag stop dan PTO sweep terlihat saat I/O sepi.
- `reuseport_cbpf` memasang steering CPU pada grup socket. Kernel yang menolaknya memakai hash default dan mencatat baris WARN.

### URING

Bentuk per-core sama dengan `.EPOLL`, dengan loop completion io_uring nyata: multishot `recvmsg` pada provided buffer ring bila kernel mendukung, selain itu kumpulan receive one-shot, dan batch send double-buffered (`UringTx`) sehingga send tidak memblokir loop.

- Saat ring tidak bisa start, worker itu jatuh ke loop epoll dan mencatatnya. Ini fallback kapabilitas per-worker, seperti `zix.Udp`, dan berbeda dari engine TCP yang `.URING`-nya tanpa fallback.
- Wait dibatasi 1 s saat kernel mendukung `EXT_ARG`, sehingga flag stop terlihat.

Model per-core mem-fan-out berdasarkan hash 4-tuple, yang benar untuk workload request / response stateless tetapi belum migration-safe sendiri: datagram yang bermigrasi bisa ter-hash ke worker yang tidak memegang connection tersebut. Connection-id steering per-core ditunda (ADR-049 fase 3).

`workers` memilih jumlah worker per-core (0 berarti satu per CPU tersedia, menghormati afinitas cgroup / taskset). Worker yang berhenti mengembalikan pin static yang masih dipegang koneksinya, lalu membebaskan table, pool, dan batch-nya.

---

## Siklus Hidup Server

```mermaid
flowchart TD
    A["Server.init(handler, config)"] --> B["server.run()"]
    B --> C{"port == 0?"}
    C -- ya --> X["ZixHttp3_Server_PortNotConfigured"]
    C -- tidak --> D{"tls == null?"}
    D -- ya --> Y["ZixHttp3_Server_TlsRequired"]
    D -- tidak --> E{"model bisa jalan di target ini?"}
    E -- tidak --> W["ZixHttp3_Server_DispatchModelUnsupported"]
    E -- ya --> F{"public_dir bisa dimasuki?"}
    F -- tidak --> V["ZixHttp3_Server_PublicDir*"]
    F -- ya --> G["pasang static cache saat public_dir diisi"]
    G --> H["dispatch model: bind, receive, serve"]
    H --> I["run() kembali, cache yang dipasang dimatikan"]
```

- `init` hanya menyimpan handler dan config. Tidak ada socket yang dibuka.
- `run()` memvalidasi, bind, memulai worker atau worker-worker, lalu memblokir.
- `deinit()` adalah no-op.

---

## Penanganan Error

`zix.Http3.Server.Error`:

| Error | Sumber | Arti |
| :- | :- | :- |
| `ZixHttp3_Server_PortNotConfigured` | `run()` | `config.port` bernilai 0 |
| `ZixHttp3_Server_TlsRequired` | `run()` | `config.tls` null, QUIC tidak punya mode cleartext |
| `ZixHttp3_Server_DispatchModelUnsupported` | `run()` | `.EPOLL` atau `.URING` di luar Linux, atau `.IOCP` / `.KQUEUE` |
| `ZixHttp3_Server_PublicDirNotFound` | `run()` | `config.public_dir` tidak ada |
| `ZixHttp3_Server_PublicDirNotADirectory` | `run()` | `config.public_dir` bukan direktori |
| `ZixHttp3_Server_PublicDirUnreadable` | `run()` | `config.public_dir` tidak bisa dibuka |
| `ZixHttp3_Server_ResolveFailed` | `run()` | `config.ip` bukan alamat IP |
| `ZixHttp3_Server_BindFailed` | `run()` | socket `.ASYNC` tidak bisa bind |
| `ZixHttp3_Server_ListenFailed` | `run()` | socket `.EPOLL` atau `.URING` tidak bisa bind |
| `ZixHttp3_Server_OutOfMemory` | `run()` | tidak ada memori untuk table, pool, atau batch worker |
| `ZixHttp3_Server_SpawnFailed` | `run()` | thread worker tidak bisa start |
| `ZixHttp3_Server_SetupFailed` | `run()` | worker tidak bisa menyiapkan loop epoll-nya |

Tiap modul primitive memiliki set `Error` sendiri bernama `ZixHttp3_<Module>_<Condition>` (mis. `ZixHttp3_Packet_Truncated`, `ZixHttp3_Protection_Decrypt`, `ZixHttp3_Qpack_IntegerOverflow`, `ZixHttp3_H3_MessageError`). Record yang dipisah ke file sendiri memiliki set-nya sendiri juga (`ZixHttp3_FlowLimit_FlowControlError`, `ZixHttp3_CryptoStream_CryptoBufferExceeded`).

---

## Ringkasan Handshake

QUIC melipat TLS 1.3 ke dalam transport. Layer deterministik pure-Zig dari RFC, builder pesan TLS 1.3 dan key schedule adalah kode `tlz` yang sudah ada dan teruji, hanya framing yang berubah (byte handshake raw masuk ke CRYPTO frame, bukan TLS record).

| Langkah | Yang terjadi |
| :- | :- |
| Initial keys | Diturunkan dari Destination Connection ID client (RFC 9001 5.2), AES-128-GCM. |
| ClientHello | Direassembly dari CRYPTO frame, X25519 key share dan transport parameter dibaca. CRYPTO frame yang berakhir melewati buffer 4096 ditolak (RFC 9000 7.5). |
| ServerHello | X25519 ECDHE, negosiasi cipher / group, di-seal ke Initial packet. Byte random datang dari `std.Io.randomSecure`: tanpa entropy ServerHello di-skip dan baris WARN dicatat. Handshake keys diturunkan. |
| Handshake flight | EncryptedExtensions (ALPN `h3` + `quic_transport_parameters`), Certificate, CertificateVerify, Finished, semuanya dalam satu CRYPTO frame yang di-seal dengan Handshake keys. Application keys 1-RTT diturunkan. |
| 1-RTT | Short-header packet, application keys, request dilayani. |

Saat batch send penuh, batch di-flush lebih dulu sebelum ServerHello atau flight di-queue, sehingga tidak ada yang di-drop. Sertifikat bisa ECDSA P-256, Ed25519, atau RSA, dari `tlz.Context` yang sama seperti engine TCP (sertifikat RSA menandatangani dengan `rsa_pss_rsae_sha256`). 0-RTT ditolak secara default.

---

## Kompresi Header (QPACK)

Jalur live memakai QPACK static table plus literal saja (RFC 9204). Request didekode, response diencode, keduanya dengan field-section prefix Required-Insert-Count-0 / Base-0 (prefix dua-byte-nol static-only).

- Decode request: menarik `:method`, `:path`, dan `accept-encoding` dari field section HEADERS (indexed field line, atau literal field line dengan static name reference). Nilai `:path` atau `accept-encoding` yang ter-Huffman-encode didekode (RFC 7541 Appendix B) ke scratch. `accept-encoding` adalah yang dipakai handler untuk menegosiasi response pre-compressed.
- Encode response: memetakan status code ke indeks static table untuk `{103, 200, 304, 404, 503}`, status lain ditulis sebagai literal, dan, saat handler menyetel `content_encoding`, menambahkan indexed `content-encoding` line (indeks static 42 br / 43 gzip), di dalam HTTP/3 HEADERS frame diikuti DATA frame. Engine hanya memancarkan header: ia tidak pernah mengompresi, handler menyajikan body yang sudah ter-coded.

QPACK dynamic table terimplementasi penuh dan teruji tetapi belum diwire ke jalur serve: tidak ada config dynamic-capacity non-zero, jadi encoder / decoder tetap static-only.

---

## Flow Control dan Loss Recovery

Jalur kirim 1-RTT menghormati limit yang diiklankan client dan sebuah congestion controller NewReno nyata.

- Flow control, sisi kirim: server membaca `initial_max_data` dan `initial_max_stream_data_bidi_local` client dari transport parameter-nya dan tidak pernah mengirim byte response melewatinya.
- Flow control, sisi terima: kedua budget handshake sekali-pakai yang diiklankan server digulir maju saat client memakainya, MAX_STREAMS untuk jumlah bidirectional stream dan MAX_DATA untuk byte request seluruh connection. Request stream yang masih dijawab atau dirakit menahan kreditnya, sehingga client tidak pernah membuka lebih dari `max_streams` sekaligus (paling banyak 128). Tiap grant menumpang sebuah reply begitu konsumsi melewati separuh window-nya, sehingga connection berumur panjang tidak pernah stall pada stream credit dan tidak pernah deadlock setelah byte budget (`initial_max_data`) habis.
- Loss recovery (RFC 9002): RTT estimator, threshold packet-reordering dan waktu, Probe Timeout dengan backoff, dan congestion window NewReno. Body response besar dipump lintas banyak packet 1-RTT dibatasi congestion window, dan pump berhenti selama setiap slot ring sent-range belum di-ack. Packet terkoalesi (response kecil, kredit, SETTINGS) disalin ke pool per worker sampai di-ack, dan dikirim lagi saat hilang.
- Handshake: flight dipecah ke sebanyak packet Handshake yang dibutuhkan rantai sertifikat. Melewati budget 3x milik alamat yang belum tervalidasi (RFC 9000 8.1), sisanya menunggu sampai client mengirim lagi. ServerHello dan packet Handshake disimpan sampai client memilikinya. Yang hilang dikirim ulang: setelah ACK yang melewatinya, Probe Timeout, atau ClientHello yang diulang.

Detail ada di [`docs/lld-http3-id.md`](lld-http3-id.md).

---

## Memory Model

| Scope | Allocator | Lifetime |
| :- | :- | :- |
| CID table (`demux.Table(Connection, 256)`) | `config.allocator` | Lifetime worker, satu per worker |
| State per-connection (`Connection`) | di dalam slot CID table | Lifetime connection, ukuran tetap (tanpa heap per-packet) |
| Reassembly pool (`reassembly.Pool`) | `config.allocator` | Lifetime worker, `max_pending_request_streams` slot sebesar `max_request_stream_bytes` |
| Batch receive / send | `config.allocator` | Lifetime worker |
| Scratch dekode | di dalam `Connection` | Dipakai ulang per packet |
| Arena handler | stack worker (`Context.ARENA_BYTES`, 4 KiB) | Satu pemanggilan handler |
| Cache file static (opt-in) | satu mapping demand-paged yang dipakai bersama semua worker dan semua engine HTTP dalam proses | Sampai server yang memasangnya kembali dari `run()` |
| Snapshot file static | di dalam slot cache, mapping anonim demand-paged dibatasi `SNAPSHOT_MAX_BYTES` (8 MiB) | Seumur hidup entry cache, dipin selama sebuah response membacanya |

Allocator harus general-purpose (mis. `std.heap.smp_allocator`), syarat yang sama seperti keluarga engine lainnya. CID table berkapasitas tetap (256 connection per worker) tanpa alokasi per-packet: table penuh men-drop connection baru alih-alih tumbuh.

---

## Catatan RFC

- **RFC 9000 (QUIC transport)**: long / short header, rekonstruksi packet number (Appendix A.3), variable-length integer (bagian 16), frame, stream, flow control, connection close, transport parameter.
- **RFC 9001 (QUIC-TLS)**: derivasi Initial secret, packet protection (header protection + AEAD), handshake CRYPTO-frame, key update.
- **RFC 9002 (QUIC recovery)**: estimasi RTT, loss detection, Probe Timeout, congestion control NewReno.
- **RFC 9114 (HTTP/3)**: layer framing dan semantik (HEADERS / DATA / SETTINGS, control stream, validasi pesan).
- **RFC 9204 (QPACK)** dan **RFC 7541 (tabel Huffman)**: kompresi header.
- **RFC 8446 (TLS 1.3)**: handshake dan key schedule, dipakai ulang dari `tlz`.

---

## Contoh

| File | Model dispatch | Port | Audiens |
| :- | :- | :- | :- |
| `examples/http3_basic.zig` | `.ASYNC` | 9063 | `/`, query-sum `/baseline2`, `/big` 256 KiB di jalur kirim multi-packet, `/negotiated` brotli, dan POST `/echo` |
| `examples/http3_static.zig` | `.ASYNC` | 9078 | fallback static dari `./public/h3` dengan cache aktif, sibling `.br`, file 256 KiB, dan 404 |

Build keduanya dengan `zig build zix-example-http3`. Jalankan dari root repo agar path sertifikat demo (`examples/certs/ecdsa_p256_*.pem`) resolve.

---

## Integrasi Logger

`ServerConfig.logger: ?*Logger = null`. Saat diisi:

- `system(level, "http3", ...)` untuk baris listening, kegagalan bind dan setup, langkah handshake, `reuseport_cbpf` yang ditolak, worker uring yang jatuh ke epoll, dan hitungan yang dilayani saat worker berhenti.
- `access("http3", method, path, status, bytes, peer, "", "")` sekali per request yang dilayani.

Tanpa logger, baris lifecycle masuk ke `std.log` dan access record dilewati.

Lihat `docs/hld-logger-id.md` untuk format baris log dan detail config.

---

## Dukungan Platform

- `.ASYNC` berjalan di setiap target: loop `recvmmsg` / `sendmmsg` ter-batch di Linux, loop `std.Io.net` portabel di tempat lain.
- `.EPOLL` dan `.URING` khusus Linux.
- Windows dan macOS diperiksa lewat cross compile.

---

## Belum Diwire (ditunda, kelengkapan RFC)

Beberapa layer terimplementasi dan diuji-unit terhadap vektor RFC tetapi belum didorong jalur serve. Mereka adalah building block untuk fase berikutnya, disimpan sebagai referensi full-RFC.

| Area | Catatan |
| :- | :- |
| QPACK dynamic table (`h3/qpack/qpack_dynamic.zig`) | Jalur live static-only, tanpa config kapasitas non-zero |
| Layer semantik HTTP/3 (`h3/h3.zig`) | Validasi pesan penuh, GOAWAY, MAX_PUSH_ID. Jalur live menangani framing request di `h3/request.zig` |
| Stream QUIC / CID pool (`quic/stream.zig`) | State machine send / receive dan NEW_CONNECTION_ID, untuk migration dan CID pooling |
| ChaCha20-Poly1305, Retry, key update (`quic/crypto.zig`) | Jalur live AES-128-GCM saja |
| CID steering per-core | ADR-049 fase 3: routing connection-id per-core sehingga model per-core menjadi migration-safe |
| Range request pada `public_dir` | Response static hanya 200 file utuh. `zix.Http1` dan `zix.Http2` menyajikan 206 / 416 (ADR-064) |

Lihat ADR-049 / ADR-050 (`docs/adr-id.md`).

---

###### end of hld-http3
