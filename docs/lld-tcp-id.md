# LLD: zix.Tcp (raw stream)

Detail implementasi internal. Untuk desainnya lihat [`docs/hld-tcp-id.md`](hld-tcp-id.md) dan ADR-022.

---

## Server.zig

### Field dan constructor

```zig
config: Config,
handler: ?HandlerFn = null,     // diisi oleh init dan initArgs
frame_fn: ?FrameFn = null,      // diisi oleh initFramed dan initFramedArgs

pub fn init(comptime handler: HandlerFn, config: Config) Error!Self
pub fn initArgs(comptime handler: HandlerFn, config: Config, args: std.process.Args) Error!Self
pub fn initFramed(comptime frame_fn: FrameFn, config: Config) Error!Self
pub fn initFramedArgs(comptime frame_fn: FrameFn, config: Config, args: std.process.Args) Error!Self
pub fn deinit(self: *Self) void        // no-op
pub fn run(self: *const Self) Error!void
```

`Server` adalah struct biasa, bukan generic factory. Callback disimpan sebagai field runtime, dan tepat satu dari `handler` dan `frame_fn` yang terisi. Parameter `comptime` di setiap constructor menjaga call site lama tidak berubah. Setiap constructor mengembalikan `ZixTcp_Server_PortNotConfigured` saat `config.port` bernilai 0. Varian `Args` menjalankan `args.applyServerArgs` lebih dulu, sehingga override `--port 0` juga ditolak.

### run()

```
gateDispatchModel(config)         <- menolak IOCP, KQUEUE, dan EPOLL / URING di luar Linux, mencatat alasannya
ignoreSigpipe()
switch config.dispatch_model:
    .ASYNC -> dispatch/async.run(config, handler, frame_fn)
    .EPOLL -> dispatch/epoll.run(config, handler, frame_fn)
    .URING -> frame_fn terisi: dispatch/uring.run(config, frame_fn)
              handler terisi:  dispatch/epoll.run(config, handler, null)
```

Gate model ditulis inline di `Server.zig`, sebagai switch exhaustive atas `DispatchModel`, sehingga model baru gagal di-compile sampai diberi arm sendiri.

### Translasi error

Setiap modul dispatch memiliki error set sendiri. `run()` menerjemahkannya sekali, dengan nama kondisi yang sama:

| Error dispatch | Error server |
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
dispatch_model: DispatchModel,              // wajib, enum Model bersama
kernel_backlog: u31 = 4096,
workers: usize = 0,                          // 0 -> satu per CPU, .ASYNC mengabaikannya
worker_stack_size_bytes: usize = 512 * 1024, // thread worker .EPOLL dan .URING
reuseport_cbpf: bool = false,                // reserved, tidak dibaca model mana pun
max_recv_buf: usize = 4 * 1024,              // buffer receive per koneksi .URING
uring_send_buf_size: usize = 64 * 1024,      // buffer send per koneksi .URING
uring_max_conns_per_worker: usize = 1 << 16, // ukuran tabel slot .URING
recv_timeout_ms: u32 = 0,                    // SO_RCVTIMEO, 0 menonaktifkan
send_timeout_ms: u32 = 0,                    // SO_SNDTIMEO, 0 menonaktifkan
logger: ?*Logger = null,
```

`DispatchModel` adalah `Model` bersama dari `src/zix/shared/dispatch.zig`, di-export ulang sebagai `zix.Tcp.DispatchModel`. Enum ini juga punya `IOCP` dan `KQUEUE`, yang ditolak `zix.Tcp`.

`max_recv_buf` hanya menentukan ukuran buffer koneksi `.URING`. `echoHandler` punya batas sendiri 4096 byte, dan frame loop blocking dibatasi `FRAME_MAX_PAYLOAD`.

---

## args.zig

```zig
pub fn applyServerArgs(config: Config, args: std.process.Args) Config
```

```
lewati argv[0]
loop atas sisanya:
    "--ip"   -> config.ip = nilai berikutnya (jika ada)
    "--port" -> config.port = parseInt(u16, nilai berikutnya), nilai salah mempertahankan port lama
```

Flag yang tidak dikenal dilewati, flag berulang memakai nilai terakhir. Slice `ip` menunjuk ke argumen proses. Di Windows dan WASI config dikembalikan apa adanya, karena `std.process.Args.Iterator.init` butuh allocator di sana.

---

## handler.zig

```zig
pub const HandlerFn = *const fn (stream: std.Io.net.Stream, io: std.Io) void;
pub fn echoHandler(stream: std.Io.net.Stream, io: std.Io) void
```

```
defer stream.close(io)
read_buf, write_buf [4096 + 4]u8, payload_buf [4096]u8 di stack
loop:
    payload = frame.readFrame(reader, payload_buf)   <- Empty, TooLarge, Closed, ReadFailed mengakhiri loop
    frame.writeFrame(writer, payload)                 <- menulis prefix dan payload, lalu flush
```

Tanpa alokasi heap. Frame berpanjang nol atau lebih dari 4096 byte menutup koneksi.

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

| Fungsi | Perilaku |
| :- | :- |
| `readFrame` | membaca panjang 4 byte big-endian, menolak 0 (`Empty`) dan panjang di atas `buf.len` (`TooLarge`), lalu membaca payload |
| `writeFrame` | menulis prefix dan payload, lalu flush. Payload di atas batas u32 adalah `TooLarge` |
| `writeAllDirectFD` | loop POSIX `write`, mengulang `EINTR`, kegagalan lain atau write 0 byte adalah `BrokenPipe` |
| `writeAllFD` | menambah ke `tl_resp_sink` saat terpasang untuk fd yang sama, selain itu `writeAllDirectFD` |
| `frameRespond` | helper balasan `FrameFn`: prefix lalu payload lewat `writeAllFD` |

Anggota `Error`: `ZixTcp_Frame_Closed`, `ZixTcp_Frame_ReadFailed`, `ZixTcp_Frame_WriteFailed`, `ZixTcp_Frame_BrokenPipe`, `ZixTcp_Frame_Empty`, `ZixTcp_Frame_TooLarge`.

`tl_resp_sink` diisi oleh worker `.URING` di sekitar setiap batch pemanggilan `FrameFn`, dan oleh frame loop blocking di sekitar setiap pemanggilan. `FrameFn` yang menulis ke koneksi lain melewati sink, sehingga byte itu sampai ke koneksi tersebut.

---

## RespSink.zig

```zig
fd: std.posix.fd_t,
buf: []u8,          // send_buf koneksi, dimiliki worker
len: usize = 0,
failed: bool = false,

pub fn append(self: *Self, bytes: []const u8) void
pub fn flush(self: *Self) void
```

- `append` menyalin ke `buf`. Saat byte tidak muat di sisa ruang, flush dilakukan lebih dulu.
- Byte yang lebih besar dari `buf` mem-flush byte yang sudah di-stage, lalu langsung ke fd. Ini aman hanya karena ring menjaga koneksi tetap half-duplex.
- Write langsung yang gagal mengisi `failed`. Worker membacanya setelah batch dan menutup koneksi.

---

## ConnArgs.zig

```zig
io: std.Io,
stream: std.Io.net.Stream,
handler: ?HandlerFn = null,
frame_fn: ?FrameFn = null,
logger: ?*Logger = null,
```

Dilewatkan by value ke io task milik satu koneksi yang diterima. Saat kedua callback terisi, `frame_fn` yang dipakai.

---

## connection.zig

```zig
pub fn applyConnTimeout(sock_fd: std.posix.socket_t, recv_ms: u32, send_ms: u32) void
pub fn getPeerAddr(fd: std.posix.fd_t, buf: []u8) []const u8
pub fn dispatchConn(args: ConnArgs) void
```

### dispatchConn()

```
peer  = getPeerAddr(fd stream)               <- "1.2.3.4:5678" atau "-"
start = std.Io.Timestamp.now(io, .awake)
setNoDelay(fd stream)                        <- best effort, tidak di Windows
frame_fn terisi -> serveFrames(stream, io, frame_fn)   <- menutup stream
handler terisi  -> handler(stream, io)                 <- handler menutup stream
keduanya kosong -> stream.close(io)
logger terisi   -> logger.conn(peer, ms berlalu, null)
```

### serveFrames() (private)

Frame loop blocking untuk server `FrameFn` di `.ASYNC` dan `.EPOLL`. Server `FrameFn` di `.URING` tidak pernah sampai ke sini, ring mem-parse frame sendiri.

```
defer stream.close(io)
payload_buf = smp_allocator.alloc(FRAME_MAX_PAYLOAD)   <- kehabisan memori membuang koneksi
sink = RespSink{ fd, buffer stack 4 KiB }              <- di-flush saat loop berakhir
loop:
    tidak ada frame utuh di buffer -> sink.flush()      <- balasan keluar sebelum read menunggu
    payload = frame.readFrame(reader, payload_buf)      <- error apa pun mengakhiri loop
    frame_fn(payload, fd) dengan tl_resp_sink = &sink
```

Balasan untuk frame yang datang bersamaan keluar dalam satu write. Tanpa `TCP_NODELAY` dan sink, `frameRespond` membuat dua write kecil, dan kernel menahan yang kedua sampai client mengakui yang pertama (sekitar 40 ms per balasan).

### applyConnTimeout()

Mengatur `SO_RCVTIMEO` dan `SO_SNDTIMEO` dari milidetik. 0 membiarkan opsi itu tidak diubah. `setsockopt` yang gagal sengaja diabaikan: koneksi tetap dilayani. No-op di Windows.

---

## log.zig

```zig
pub fn logSystem(config: Config, level: Logger.Level, comptime fmt: []const u8, args: anytype) void
```

Diarahkan ke `config.logger.system(level, "tcp", ...)`, atau ke `std.log` dengan level yang sama saat tidak ada logger.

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
        error lain                   -> log WARN, tetap accept (setelah 10 ms bila
                                        descriptor atau memori habis)
    applyConnTimeout(fd stream, recv_timeout_ms, send_timeout_ms)
    group.concurrent(io, dispatchConn, ConnArgs)    <- ConcurrencyUnavailable menjalankannya inline
```

Group membebaskan setiap task saat task kembali, dan meng-cancel task yang masih terbuka saat `run()` kembali.

---

## dispatch/epoll.zig

```zig
pub fn run(config: Config, handler: ?HandlerFn, frame_fn: ?FrameFn) Error!void
```

```
workers = config.workers, 0 -> std.Thread.getCpuCount()
address = resolve(ip, port)                         <- ZixTcp_Epoll_ResolveFailed
bind satu listener per worker (reuse_address = true) <- ZixTcp_Epoll_ListenFailed, bind yang sudah ada ditutup lagi
stop, failed: std.atomic.Value(bool)
spawn worker dengan stack_size = worker_stack_size_bytes   <- ZixTcp_Epoll_SpawnFailed
log "listening on ip:port (epoll, N workers)"
join setiap worker
failed -> ZixTcp_Epoll_SetupFailed
```

Per worker (`workerMain`):

```
listener dibuat non-blocking, epoll_create1, epoll_ctl ADD listener   <- kegagalan apa pun: failSetup
group: std.Io.Group, defer group.cancel(io)
while !stop:
    epoll_wait(events, 512, 1000 ms)
    listener readable -> acceptAll:
        loop accept4(CLOEXEC) sampai EAGAIN (EINTR dan ECONNABORTED diulang)
            descriptor atau memori habis -> AcceptPause: listener tidak dipantau 10 ms
            applyConnTimeout(fd, recv_timeout_ms, send_timeout_ms)
            group.concurrent(io, dispatchConn, ConnArgs)   <- inline saat tidak ada sisa konkurensi
```

`failSetup` mengisi `failed` dan `stop`, sehingga satu worker yang rusak menghentikan grup dalam satu batas `epoll_wait`. Tidak ada CBPF steering, tidak ada CPU pinning, dan tidak ada laporan bind grup.

---

## dispatch/uring.zig

```zig
pub fn run(config: Config, frame_fn: FrameFn) Error!void
```

Bentuknya sama dengan `dispatch/epoll.zig`: resolve, bind satu listener per worker, spawn dengan `worker_stack_size_bytes`, join, lalu `failed -> ZixTcp_Uring_SetupFailed`.

Per worker (`workerMain`):

```
worker = UringWorker.init(allocator, config, fd listener, frame_fn)   <- di thread ini, kegagalan: failSetup
defer worker.deinit()
worker.service(stop)                                                   <- kegagalan: failSetup
log "uring worker N: M frames served"
```

Ring dibangun di thread worker karena dibuat dengan `IORING_SETUP_SINGLE_ISSUER`. Tidak ada fallback ke `.EPOLL`: ring yang tidak bisa dibuat menggagalkan run.

---

## dispatch/UringWorker.zig

### Field

```zig
ring: IoUring,
slots: []?*Conn,            // diindeks fd, demand-paged (slab.mapZeroedSlots)
listener_fd: std.posix.fd_t,
allocator: std.mem.Allocator,
frame_fn: FrameFn,
recv_buf_size: usize,       // config.max_recv_buf
send_buf_size: usize,       // config.uring_send_buf_size
gen_counter: u24 = 0,
accept_pending: bool = false,
frames_served: u64 = 0,

pub fn init(allocator, config: Config, listener_fd, frame_fn: FrameFn) Error!Self
pub fn deinit(self: *Self) void            // menutup dan membebaskan setiap koneksi terbuka
pub fn service(self: *Self, stop: *std.atomic.Value(bool)) Error!void
```

Anggota `Error`: `ZixTcp_UringWorker_OutOfMemory`, `ZixTcp_UringWorker_MapFailed`, `ZixTcp_UringWorker_SetupFailed`, `ZixTcp_UringWorker_WaitFailed`.

### Setup ring dan wait

- `initRing`: 4096 entri SQ, 16384 entri CQ, `SINGLE_ISSUER | DEFER_TASKRUN | CQSIZE | CLAMP`, ring polos saat kernel menolak flag tersebut.
- `waitOnce`: submit dan tunggu satu completion, dibatasi 1 detik lewat `IORING_ENTER_EXT_ARG` saat kernel mendukungnya, sehingga loop melihat `stop`.
- `service` menguras hingga 512 CQE per putaran dan merutekan masing-masing berdasarkan tag `user_data`.

### Codec user_data (private)

```
bit 63..56  OpKind (accept, recv, send, close, accept_resume)
bit 55..32  gen (u24)
bit 31..0   fd (bit cast dari i32)
```

`lookup` membuang completion yang slot-nya kosong atau `gen`-nya berbeda, sehingga completion tidak pernah mendarat di koneksi yang memakai ulang fd yang sama.

### Penanganan completion

| Completion | Aksi |
| :- | :- |
| accept | menutup fd di luar tabel slot, mengatur `TCP_NODELAY`, mengalokasikan `Conn` (`buf` = `max_recv_buf`, `send_buf` = `uring_send_buf_size`), memberi `gen`, arm recv. Arm ulang multishot accept saat kernel mengakhirinya |
| recv | `res <= 0` memulai close. Selain itu menambah `filled`, menjalankan `dispatch`, lalu send, close, atau arm recv |
| send | kegagalan memulai close. Send pendek memajukan `staged_off` dan mengirim sisanya. Send penuh menutup saat `closing`, selain itu arm recv |
| close | tidak ada aksi |
| accept_resume | jeda 10 ms setelah accept tanpa descriptor kosong selesai, arm accept lagi |

### dispatch() (private)

```
sink = RespSink{ fd, send_buf }, frame.tl_resp_sink = &sink (dikosongkan setelah batch)
selama minimal 4 byte tersisa:
    len = readInt(u32, big-endian)
    len == 0, len > FRAME_MAX_PAYLOAD, atau 4 + len > buf.len -> close setelah batch ini
    frame belum lengkap -> berhenti
    frame_fn(payload, fd), frames_served += 1
pindahkan sisa frame parsial ke depan buf
staged = sink.len
sink.failed -> close
```

### Close

`beginClose` menandai koneksi `closing` dan menunggu send yang sedang berjalan, atau mengirim balasan yang sudah di-stage lebih dulu. `finishClose` mengosongkan slot, membebaskan buffer, dan mengirim close lewat ring, atau menutup fd langsung saat submission queue penuh.

---

###### end of lld-tcp
