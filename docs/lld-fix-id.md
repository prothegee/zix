# LLD: zix.Fix (internal)

Detail implementasi internal. Untuk desain lihat [`docs/hld-fix-id.md`](hld-fix-id.md) dan ADR-024.

---

## Server.zig

### Field dan constructor

```zig
config: Config,
handler: ?HandlerFn = null,     // null mempertahankan mode echo

pub fn init(handler: ?HandlerFn, config: Config) Error!Self
pub fn deinit(self: *Self) void        // no-op
pub fn run(self: *const Self) Error!void
```

`Server` adalah struct biasa, bukan generic factory. `init` mengembalikan `ZixFix_Server_PortNotConfigured` saat `config.port` bernilai 0 dan tidak membuka socket.

### run()

```
gateDispatchModel(config)         <- menolak IOCP, KQUEUE, dan EPOLL / URING di luar Linux, mencatat alasannya
ignoreSigpipe()
opts = serveOpts()                <- logger, default_heartbeat_secs, ketiga timeout, handler
switch config.dispatch_model:
    .ASYNC -> dispatch/async.run(config, opts)
    .EPOLL -> dispatch/epoll.run(config, opts)
    .URING -> dispatch/uring.run(config, opts)
```

Gate model ada inline di `Server.zig`, ditulis sebagai switch exhaustive atas `DispatchModel`, sehingga model baru gagal di-compile sampai mendapat arm sendiri.

### Translasi error

Setiap modul dispatch memiliki error set sendiri. `run()` menerjemahkannya sekali, dengan nama kondisi yang sama:

| Error dispatch | Error server |
| :- | :- |
| `ZixFix_Async_ResolveFailed`, `ZixFix_Epoll_ResolveFailed`, `ZixFix_Uring_ResolveFailed` | `ZixFix_Server_ResolveFailed` |
| `ZixFix_Async_ListenFailed`, `ZixFix_Epoll_ListenFailed`, `ZixFix_Uring_ListenFailed` | `ZixFix_Server_ListenFailed` |
| `ZixFix_Epoll_Unsupported`, `ZixFix_Uring_Unsupported` | `ZixFix_Server_Unsupported` |
| `ZixFix_Epoll_OutOfMemory`, `ZixFix_Uring_OutOfMemory` | `ZixFix_Server_OutOfMemory` |
| `ZixFix_Epoll_SpawnFailed`, `ZixFix_Uring_SpawnFailed` | `ZixFix_Server_SpawnFailed` |
| `ZixFix_Epoll_SetupFailed`, `ZixFix_Uring_SetupFailed` | `ZixFix_Server_SetupFailed` |

---

## Config.zig dan ServeOpts.zig

```zig
// Config.zig
io: std.Io,
ip: []const u8,
port: u16,
comp_id: []const u8,
dispatch_model: DispatchModel,              // wajib, enum Model bersama
kernel_backlog: u31 = 1024,
workers: usize = 0,                          // 0 -> cpu_affinity.availableCpuCount()
worker_stack_size_bytes: usize = 512 * 1024, // thread worker .EPOLL dan .URING
reuseport_cbpf: bool = false,                // CPU steering untuk grup listener
uring_send_buf_size: usize = 64 * 1024,      // buffer kirim per koneksi .URING
uring_max_conns_per_worker: usize = 1 << 16, // ukuran tabel slot .URING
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

`ServeOpts` adalah yang dibutuhkan setiap sesi. `Server` menyalinnya dari config sekali, sehingga model dispatch dan `serveConn` tidak pernah membaca `Config` per pesan.

---

## Tipe wire: wire.zig, tag.zig, msg_type.zig, Field.zig, BuildField.zig

```zig
pub const SOH: u8 = 0x01;
pub const VERSION: []const u8 = "FIX.4.2";
pub const MAX_FIELDS: usize = 64;
pub const MAX_MSG_SIZE: usize = 8192;

pub const Tag = enum(u16) { Account = 1, ..., NoLegs = 555, _ };   // 55 tag bernama

// Field.zig dan BuildField.zig, dua field yang sama
tag: Tag,
value: []const u8,
```

`msg_type.zig` menyimpan 44 string MsgType sebagai nilai `pub const` di file scope, di-export sebagai namespace `zix.Fix.MsgType`. `Field.value` meminjam buffer terima: valid sampai buffer itu bergeser.

---

## parser.zig

```zig
pub fn trailerStart(buf: []const u8) ?usize
pub fn findMessageEnd(buf: []const u8) ?usize
pub fn parseFields(buf: []const u8, out: []Field) Error!usize
pub fn getField(fields: []const Field, tag: Tag) ?[]const u8
pub fn seqNum(fields: []const Field) u64
```

| Fungsi | Perilaku |
| :- | :- |
| `trailerStart` | indeks `SOH 1 0 =` pertama (SOH di depan tag 10), atau null |
| `findMessageEnd` | dari `trailerStart`, SOH berikutnya mengakhiri pesan. Mengembalikan satu setelahnya, atau null saat trailer belum ada atau belum ditutup |
| `parseFields` | pasangan `tag=value SOH` berurutan. Field terakhir tanpa SOH tidak di-parse. Tag yang bukan angka u16 adalah `ZixFix_Parser_BadTag`, `out` yang penuh sebelum akhir adalah `ZixFix_Parser_TooManyFields` |
| `getField` | pemindaian linear, field pertama dengan tag itu yang dipakai |
| `seqNum` | MsgSeqNum sebagai u64 untuk log sesi, 0 saat tidak ada atau bukan angka |

SOH di depan `10=` mencegah `10=` di dalam sebuah nilai mengakhiri pesan terlalu awal.

---

## checksum.zig

```zig
pub fn computeChecksum(buf: []const u8) u8
pub fn verifyChecksum(raw: []const u8) bool
```

- `computeChecksum` menjumlahkan setiap byte dengan penjumlahan `u8` wrapping, yaitu jumlah mod 256.
- `verifyChecksum` mencari trailer dengan `parser.trailerStart`, mem-parse nilai tag 10 sebagai `u8` (nol di depan opsional, lebih dari 255 atau bukan angka bernilai false), lalu membandingkannya dengan checksum setiap byte sampai dan termasuk SOH di depan `10=`.

---

## builder.zig

```zig
pub fn buildMessage(out: []u8, sender: []const u8, target: []const u8, seq: u32,
    msgtype: []const u8, extra: []const BuildField) Error!usize
```

```
body (stack, MAX_MSG_SIZE) = 35=msgtype SOH 49=sender SOH 56=target SOH 34=seq SOH
                             52=20260520-00:00:00 SOH, lalu tag=value SOH per field extra
out = 8=FIX.4.2 SOH 9=len(body) SOH, lalu body
out += 10=CCC SOH                <- tiga digit, checksum setiap byte sebelumnya
return jumlah byte yang ditulis
```

Body dibangun lebih dulu, sehingga BodyLength ditulis sekali tanpa tambalan placeholder. Bagian yang tidak muat adalah `ZixFix_Builder_MessageTooLarge`. SendingTime tetap `20260520-00:00:00`, sehingga output identik byte demi byte dengan tree lama.

---

## clock.zig

```zig
pub fn wallClockNs() u64     // CLOCK_REALTIME, RtlGetSystemTimePrecise di Windows
pub fn monotonicMs() u64     // CLOCK_MONOTONIC, performance counter di Windows
```

Keduanya mengembalikan 0 saat clock tidak bisa dibaca. `wallClockNs` adalah basis `Context.deadline_ns`. `monotonicMs` mencatat `Session.last_activity_ms` di ring.

---

## Session.zig dan Answer.zig

```zig
// Session.zig
seq_out: u32 = 1,                        // MsgSeqNum pesan keluar berikutnya
peer_comp_id: [MAX_COMP_ID]u8 = undefined,
peer_len: usize = 0,                     // 0 sampai Logon
sent_test_request: bool = false,
last_activity_ms: u64 = 0,               // hanya ring, monotonic

pub const MAX_COMP_ID: usize = 64;
pub fn peer(self: *const Self) []const u8
pub fn loggedOn(self: *const Self) bool  // peer_len > 0
pub fn remember(self: *Self, sender: []const u8) bool   // false bila melebihi MAX_COMP_ID

// Answer.zig
bytes: []const u8,                       // satu balasan yang sudah dibangun
close: bool = false,                     // tutup setelah mengirimnya
label: []const u8,                       // state untuk log session()
```

Satu `Session` melayani kedua loop: variabel lokal stack di `serveConn`, field di setiap koneksi ring.

---

## admin.zig

```zig
pub fn isAdmin(msgtype: []const u8) bool      // A, 5, 0, 1
pub fn answer(out, session, comp_id, default_heartbeat_secs, fields, msgtype) Error!Answer
pub fn idle(out, session, comp_id) Error!Answer
```

`answer` membangun setiap balasan engine. Setiap balasan dibangun dengan `comp_id` sebagai sender, `session.peer()` sebagai target, dan `session.seq_out`, yang lalu bertambah.

| MsgType | Balasan | label | close |
| :- | :- | :- | :- |
| `A` | `remember(sender)`, lalu Logon dengan `98=0` dan `108` (nilai peer atau default) | `Logon` | tidak |
| `5` | Logout | `Logout` | ya |
| `0` | Heartbeat, dengan TestReqID peer bila ada | `Heartbeat` | tidak |
| `1` | Heartbeat dengan `112` (TestReqID peer, atau `0`) | `TestRequest` | tidak |
| lainnya | echo: field body tanpa envelope (8, 9, 35, 49, 56, 34, 52, 10) | `msg` | tidak |

`idle` adalah langkah heartbeat: TestRequest dengan `112` = nomor urut berikutnya dan `sent_test_request` diisi, atau Logout dengan `close` saat sudah ada TestRequest yang belum dijawab.

Member `Error`: `ZixFix_Admin_CompIdTooLong` (SenderCompID Logon melebihi 64 byte), `ZixFix_Admin_MessageTooLarge`.

---

## Request.zig, Response.zig, Context.zig

```zig
// Request.zig
fields: []const Field,
pub fn getField(self: Self, tag: Tag) ?[]const u8

// Response.zig
sender_comp_id: []const u8,     // peer
target_comp_id: []const u8,     // comp_id
_fd: std.posix.fd_t,
_seq_out: *u32,                 // sequence sesi
_io: std.Io,
sent: bool = false,
pub fn sendMessage(self: *Self, msg_type: []const u8, extra: []const BuildField) Error!void

// Context.zig
sender_comp_id: []const u8,
target_comp_id: []const u8,
deadline_ns: ?u64 = null,
io: std.Io,
allocator: std.mem.Allocator,   // FixedBufferAllocator atas arena stack 4 KiB
_fd: std.posix.fd_t,
_seq_out: *u32,
pub const ARENA_BYTES: usize = 4096;
```

`sendMessage` membangun dengan `target_comp_id` sebagai sender dan `sender_comp_id` sebagai target, menaikkan `_seq_out`, mengisi `sent`, lalu menulis lewat `writer.writeAllFD`. Pesan yang sudah dibangun tetap memakai nomor urutnya walaupun penulisan gagal. Member `Error`: `ZixFix_Response_MessageTooLarge`, `ZixFix_Response_BrokenPipe`.

Helper deadline `Context` jenuh (saturate), tidak wrap: `setTimeout(ms)` dan `withTimeout(ms)` mengisi `wallClockNs() + ms`, `withDeadline` mengisi nilai absolut, dan `isExpired` serta `timedOut` membandingkan dengan `wallClockNs()`.

---

## handler.zig dan router.zig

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
    arena [4096]u8 di stack, FixedBufferAllocator di atasnya
    ctx = Context{ peer, comp_id, io, allocator arena, fd, &session.seq_out }
    handler_timeout_ms > 0 -> ctx.setTimeout(handler_timeout_ms)
    invokeHandler(handler_fn, fields, &ctx)

invokeHandler:
    req = Request{ fields }, res = Response dari ctx
    handler_fn(&req, &res, ctx) error -> res.sent ? tidak ada
                                          : Reject 35=3, 45=MsgSeqNum (atau 0), 58="handler error"

Router.dispatch:
    msgtype = req.getField(.MsgType) atau return
    route pertama dengan msg_type == msgtype:
        timeout_ms > 0 -> deadline_ns = min(deadline_ns, now + timeout_ms)
        return route.handler(req, res, ctx)
```

Reject bersifat best effort: penulisan yang gagal dibuang, tidak ada lagi pihak yang perlu diberi tahu. `HandlerFn` adalah satu-satunya `anyerror` di tree.

---

## writer.zig dan RespSink.zig

```zig
// writer.zig
pub threadlocal var tl_resp_sink: ?*RespSink = null;
pub fn writeAllDirectFD(fd: std.posix.fd_t, data: []const u8) Error!void
pub fn writeAllFD(io: std.Io, fd: std.posix.fd_t, data: []const u8) Error!void

// RespSink.zig
fd: std.posix.fd_t,
buf: []u8,          // send_buf koneksi, dimiliki worker
len: usize = 0,
failed: bool = false,
pub fn append(self: *Self, bytes: []const u8) void
pub fn flush(self: *Self) void
```

| Fungsi | Perilaku |
| :- | :- |
| `writeAllDirectFD` | loop POSIX `write`, mengulang `EINTR`, kegagalan lain atau write 0 byte adalah `ZixFix_Writer_BrokenPipe` |
| `writeAllFD` | menambahkan ke `tl_resp_sink` bila terpasang (tidak di Windows), selain itu menulis lewat stream writer `std.Io` |
| `RespSink.append` | menyalin ke `buf`, flush lebih dulu bila byte tidak muat. Byte yang lebih besar dari `buf` di-flush, lalu langsung ke fd |
| `RespSink.flush` | menulis byte yang di-stage. Penulisan yang gagal mengisi `failed` |

`tl_resp_sink` hanya diisi worker `.URING` di sekitar satu batch. Di `serveConn` nilainya tetap null, sehingga balasan handler langsung ke socket.

---

## serve.zig

```zig
pub fn serveConn(stream: std.Io.net.Stream, io: std.Io, comp_id: []const u8,
    opts: ServeOpts) Error!void
```

```
defer stream.close(io)
buffer baca [16 KiB], buffer tulis [8 KiB], session = Session{}
loop:
    nextMessage:
        findMessageEnd(reader.buffered()) -> satu pesan utuh siap
        buffer penuh                      -> ZixFix_Serve_MessageTooLarge
        budget = heartbeat_timeout_ms, selain itu conn_timeout_ms
        poll.waitReady(fd, budget)        <- Unsupported (Windows) membaca dan memblokir
            timeout: heartbeat mati atau belum logon -> selesai
                     selain itu admin.idle, kirim, selesai bila Logout
        reader.fillMore()                 <- EndOfStream atau ReadFailed mengakhiri sesi
    sent_test_request = false
    handleMessage(raw):
        parseFields, verifyChecksum, MsgType   <- kegagalan apa pun mengakhiri sesi
        handler diisi, bukan admin, sudah logon -> runHandler, log "dispatch"
        selain itu admin.answer, tulis dan flush, log label, tutup bila Logout
    reader.toss(end)
```

Panggilan private mengembalikan `Inner = Error || admin.Error`. `serveConn` menerjemahkannya sekali menjadi `ZixFix_Serve_MessageTooLarge`, `ZixFix_Serve_WriteFailed`, atau `ZixFix_Serve_CompIdTooLong`.

---

## ring.zig dan RingResult.zig

```zig
pub fn processRing(session: *Session, comp_id, opts: ServeOpts, recv: []const u8, fd, io)
    RingResult
pub fn heartbeatTick(session: *Session, comp_id, fd, now_ms: u64, hb_ms: u32) bool

// RingResult.zig
consumed: usize = 0,
close: bool = false,
served: usize = 0,
```

`processRing` adalah langkah per pesan yang sama dengan `serveConn`, tanpa reader: menjawab setiap pesan utuh di `recv`, menulis lewat `writer.writeAllFD` (sink), dan berhenti di pesan pertama yang mengakhiri sesi. `consumed` adalah jumlah byte pesan utuh, worker menyimpan sisanya.

`heartbeatTick` tidak melakukan apa pun saat timer mati, sebelum Logon, atau saat sesi aktif dalam `hb_ms`. Selain itu ia menulis `admin.idle` langsung ke fd dan mengembalikan true bila itu Logout, sehingga worker me-reap sesi.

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

`dispatchConn` menjalankan `serveConn` dan membuang error-nya: sesi sudah selesai dan stream-nya sudah ditutup. `logSystem` diarahkan ke `config.logger.system(level, "fix", ...)`, atau ke `std.log` dengan level yang sama saat tidak ada logger.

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
        error lain                   -> log WARN, tetap accept (setelah 10 ms bila
                                        descriptor atau memori habis)
    group.concurrent(io, dispatchConn, ConnArgs)    <- ConcurrencyUnavailable menjalankannya inline
```

---

## dispatch/epoll.zig

```zig
pub fn run(config: Config, opts: ServeOpts) Error!void
```

```
workers = config.workers, 0 -> cpu_affinity.availableCpuCount()
address = resolve(ip, port)                         <- ZixFix_Epoll_ResolveFailed
bind satu listener per worker (reuse_address = true) <- ZixFix_Epoll_ListenFailed, bind ditutup lagi
reuseport_cbpf -> reuseport.attachCpuSteering(listener 0, workers), ditolak: log WARN
spawn worker dengan stack_size = worker_stack_size_bytes   <- ZixFix_Epoll_SpawnFailed
log "listening on ip:port (epoll, N workers)"
join setiap worker
failed -> ZixFix_Epoll_SetupFailed
```

Per worker (`workerMain`):

```
cpu_affinity.pinToCpu(worker_id)
listener non-blocking, epoll_create1, epoll_ctl ADD listener   <- kegagalan apa pun: failSetup
group: std.Io.Group, defer group.cancel(io)
while !stop:
    epoll_wait(events, 512, 1000 ms)
    listener readable -> acceptAll:
        loop accept4(CLOEXEC) sampai EAGAIN (EINTR dan ECONNABORTED diulang)
            descriptor atau memori habis -> AcceptPause: listener tidak dipantau 10 ms
            group.concurrent(io, dispatchConn, ConnArgs)   <- inline saat konkurensi habis
log "epoll worker N: M conns accepted"
```

`failSetup` mengisi `failed` dan `stop`, sehingga satu worker yang rusak menghentikan grup dalam satu batas `epoll_wait`.

---

## dispatch/uring.zig

```zig
pub fn run(config: Config, opts: ServeOpts) Error!void
```

Bentuknya sama dengan `dispatch/epoll.zig`: resolve, bind satu listener per worker, CPU steering, spawn dengan `worker_stack_size_bytes`, join, lalu `failed -> ZixFix_Uring_SetupFailed`.

Per worker (`workerMain`):

```
cpu_affinity.pinToCpu(worker_id)
worker = UringWorker.init(allocator, config, fd listener, opts)   <- di thread ini, gagal: log, failSetup
defer worker.deinit()
worker.service(stop)                                               <- gagal: log, failSetup
log "uring worker N: M messages served"
```

Ring dibangun di thread worker karena dibuat dengan `IORING_SETUP_SINGLE_ISSUER`. Tidak ada fallback ke `.EPOLL`: ring yang tidak bisa dibuat menggagalkan run.

---

## dispatch/UringWorker.zig

### Field

```zig
ring: IoUring,
slots: []?*Conn,            // berindeks fd, demand-paged (slab.mapZeroedSlots)
listener_fd: std.posix.fd_t,
allocator: std.mem.Allocator,
comp_id: []const u8,
opts: ServeOpts,
io: std.Io,
send_buf_size: usize,       // config.uring_send_buf_size
hb_ms: u32,                 // opts.heartbeat_timeout_ms, 0 = tanpa timer
hb_timespec: linux.kernel_timespec,
gen_counter: u24 = 0,
accept_pending: bool = false,
timeout_pending: bool = false,
messages_served: u64 = 0,

pub fn init(allocator, config: Config, listener_fd, opts: ServeOpts) Error!Self
pub fn deinit(self: *Self) void            // ring dulu, lalu setiap koneksi yang terbuka
pub fn service(self: *Self, stop: *std.atomic.Value(bool)) Error!void
```

Member `Error`: `ZixFix_UringWorker_OutOfMemory`, `ZixFix_UringWorker_MapFailed`, `ZixFix_UringWorker_SetupFailed`, `ZixFix_UringWorker_WaitFailed`.

`Conn` private menyimpan `fd`, `gen`, `buf` (buffer terima 64 KiB), `filled`, `send_buf`, `staged`, `staged_off`, `inflight`, `closing`, dan `Session` koneksi.

### Setup ring dan wait

- `initRing`: 4096 entri SQ, 16384 entri CQ, `SINGLE_ISSUER | DEFER_TASKRUN | CQSIZE | CLAMP`, ring biasa saat kernel menolak flag itu.
- `waitOnce`: submit dan menunggu satu completion, dibatasi 1 detik lewat `IORING_ENTER_EXT_ARG` bila kernel punya, sehingga loop melihat `stop`.
- `service` meng-arm multishot accept dan timeout heartbeat, lalu menguras sampai 512 CQE per pass dan mengarahkan masing-masing berdasarkan tag `user_data`. Arm accept atau timeout yang gagal diulang di pass berikutnya. Saat accept berakhir karena descriptor atau memori habis, timeout 10 ms (`accept_resume`) yang memasang accept berikutnya.

### Codec user_data (private)

```
bit 63..56  OpKind (accept, recv, send, close, timeout, accept_resume)
bit 55..32  gen (u24)
bit 31..0   fd (bit cast dari i32)
```

`lookup` membuang completion yang slot-nya kosong atau `gen`-nya berbeda, sehingga completion tidak pernah mendarat di koneksi yang memakai ulang fd yang sama.

### Penanganan completion

| Completion | Aksi |
| :- | :- |
| accept | menutup fd di luar tabel slot, mengisi `TCP_NODELAY`, mengalokasikan `Conn`, mencatat `gen`, meng-arm recv. Meng-arm ulang multishot accept saat kernel mengakhirinya |
| recv | `res <= 0` atau `closing` memulai close. Selain itu menambah `filled`, mencatat `last_activity_ms`, mengosongkan `sent_test_request`, menjalankan `dispatch`, lalu send, close, atau arm recv |
| send | kegagalan memulai close. Send pendek menggeser `staged_off` dan mengirim sisanya. Send penuh menutup saat `closing`, selain itu meng-arm recv |
| timeout | `heartbeatTick` di setiap sesi yang terbuka, `reap` sesi yang di-logout, arm ulang timer |
| close | tidak ada yang dilakukan |
| accept_resume | jeda 10 ms setelah accept tanpa descriptor kosong selesai, arm accept lagi |

### dispatch() (private)

```
sink = RespSink{ fd, send_buf }, writer.tl_resp_sink = &sink (dikosongkan setelah batch)
result = ring.processRing(&conn.session, comp_id, opts, buf[0..filled], fd, io)
messages_served += result.served
pindahkan byte setelah result.consumed ke depan buf
staged = sink.len
result.close atau sink.failed -> tutup setelah balasan yang di-stage terkirim
```

Koneksi yang buffer-nya penuh tanpa pesan utuh ditutup saat recv berikutnya di-arm.

### Close

`beginClose` menandai koneksi `closing` dan menunggu send yang masih berjalan, atau mengirim balasan yang di-stage lebih dulu. `finishClose` mengosongkan slot, membebaskan buffer, dan mengirim close ring, atau menutup fd langsung saat submission queue penuh. `reap` (Logout heartbeat) hanya mengisi `closing` dan men-shutdown socket: recv yang tertunda lalu selesai dengan 0 dan membebaskan koneksi, sehingga tidak ada buffer yang dibebaskan di bawah operasi kernel.

---

###### end of lld-fix
