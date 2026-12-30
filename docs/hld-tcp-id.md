# HLD: zix.Tcp (raw stream)

Server raw TCP stream. Byte-stream generik melalui IP, dengan format frame length-prefixed untuk handler bawaan dan jalur framed. Server dibangun dalam salah satu dari dua bentuk: `HandlerFn` per-connection yang memiliki stream, atau `FrameFn` per-frame yang dipanggil engine sekali per frame. Bentuk `FrameFn` adalah satu-satunya yang berjalan native di ring io_uring (`.URING`).

Client TCP tidak lagi bagian dari `zix.Tcp`. Client pindah ke `zix.Client.Tcp`, yang belum di-port.

---

## Status

Server sudah diimplementasi. Client belum di-port (`zix.Client.Tcp`). Lihat ADR-022 untuk dasar keputusan desain awal.

---

## Tujuan

- Eksplisit daripada implisit: pola config dan dispatch model yang sama seperti `zix.Http1`.
- Pemanggil memiliki handler: `HandlerFn = *const fn (stream: std.Io.net.Stream, io: std.Io) void`, bentuknya sama dengan `zix.Uds.HandlerFn`.
- Satu format frame, dipakai bersama oleh `echoHandler`, frame loop blocking, dan ring worker (`frame.zig`).
- `.ASYNC` di semua platform, `.EPOLL` dan `.URING` di Linux. `run()` menolak model yang tidak bisa dijalankan target dengan `ZixTcp_Server_DispatchModelUnsupported`, sebelum ada yang di-bind.
- `initArgs` dan `initFramedArgs` mengganti `--ip` dan `--port` saat runtime, tanpa build ulang.
- Tidak ada dependensi lintas protokol: berkas di `src/zix/tcp/` tidak mengimpor `http1/` atau `http2/`.

---

## Struktur Berkas

```
src/zix/tcp
|
|___/dispatch
|   |___UringWorker.zig      (satu ring io_uring: accept, recv, parse frame, send)
|   |___async.zig            (.ASYNC: satu accept loop, satu io task per koneksi)
|   |___epoll.zig            (.EPOLL: worker epoll shared-nothing)
|   |___uring.zig            (.URING framed: bind, spawn, dan join ring worker)
|
|___/http1                   (zix.Http1, engine terpisah)
|___/http2                   (zix.Http2 dan zix.Grpc, engine terpisah)
|___Config.zig               (config server, di-export sebagai ServerConfig)
|___ConnArgs.zig             (yang dibutuhkan satu koneksi yang diterima)
|___RespSink.zig             (buffer balasan coalescing untuk frame loop)
|___Server.zig               (Server: varian init, gate model, run)
|___Tcp.zig                  (namespace: zix.Tcp)
|___args.zig                 (override --ip dan --port)
|___connection.zig           (melayani satu koneksi, timeout socket, nama peer)
|___frame.zig                (format frame, FrameFn, frameRespond)
|___handler.zig              (HandlerFn, echoHandler)
|___log.zig                  (baris lifecycle ke logger atau std.log)
```

Export dari `src/zix/lib.zig`:

```zig
pub const Tcp = @import("tcp/Tcp.zig");
```

---

## API Publik

| Simbol | Tipe | Deskripsi |
| :- | :- | :- |
| `zix.Tcp.Server` | struct | `init(handler, config)`, `initArgs(handler, config, args)`, `initFramed(frame_fn, config)`, `initFramedArgs(frame_fn, config, args)`, lalu `run()` dan `deinit()`. Field: `config`, `handler`, `frame_fn` |
| `zix.Tcp.ServerConfig` | struct | `io`, `ip`, `port`, `dispatch_model` (wajib), `kernel_backlog` (4096), `workers` (0), `worker_stack_size_bytes` (512 KiB), `reuseport_cbpf` (false, reserved), `max_recv_buf` (4096), `uring_send_buf_size` (64 KiB), `uring_max_conns_per_worker` (65536), `recv_timeout_ms` (0), `send_timeout_ms` (0), `logger` (null) |
| `zix.Tcp.DispatchModel` | enum(u8) | Enum model bersama: `ASYNC=0`, `EPOLL=1`, `URING=2`, `IOCP=3`, `KQUEUE=4`. TCP menjalankan `ASYNC`, `EPOLL`, dan `URING` |
| `zix.Tcp.HandlerFn` | tipe | `*const fn (stream: std.Io.net.Stream, io: std.Io) void` (per-connection, memiliki dan menutup stream) |
| `zix.Tcp.FrameFn` | tipe | `*const fn (payload: []const u8, fd: std.posix.fd_t) void` (per-frame, tidak pernah memiliki koneksi) |
| `zix.Tcp.frameRespond` | fn | `fn (fd: std.posix.fd_t, payload: []const u8) Error!void`: mengirim satu balasan length-prefixed dari `FrameFn` |
| `zix.Tcp.echoHandler` | fn | `HandlerFn` bawaan: membaca frame length-prefixed dan memantulkan setiap frame kembali. Dilewatkan secara eksplisit ke `init` |

Dihapus dari surface lama:

| Simbol lama | Sekarang |
| :- | :- |
| `zix.Tcp.Client`, `zix.Tcp.ClientConfig` | `zix.Client.Tcp`, `zix.Client.Tcp.Config` (belum di-port) |
| `zix.Tcp.Http` | dihapus, dulu menunjuk ke engine HTTP lama |

---

## Constructor

`zix.Tcp.Server` adalah struct biasa dengan empat constructor: dua bentuk callback, masing-masing dengan varian polos dan varian CLI-arg.

| Constructor | Bentuk callback | Tambahan |
| :- | :- | :- |
| `init(handler, config)` | `HandlerFn` per-connection (memiliki stream, boleh blocking) | mengisi `handler` |
| `initArgs(handler, config, args)` | `HandlerFn` per-connection | menerapkan `--ip` dan `--port` dari `args` lebih dulu |
| `initFramed(frame_fn, config)` | `FrameFn` per-frame (tidak pernah memiliki koneksi) | mengisi `frame_fn`, satu-satunya bentuk yang berjalan di ring `.URING` |
| `initFramedArgs(frame_fn, config, args)` | `FrameFn` per-frame | menerapkan `--ip` dan `--port` dari `args` lebih dulu |

- Setiap constructor mengisi tepat satu dari `handler` dan `frame_fn`. Callback adalah field runtime, parameter `comptime` dipertahankan agar call site yang sudah ada tidak berubah.
- Setiap constructor mengembalikan `ZixTcp_Server_PortNotConfigured` saat port akhirnya 0. Tidak ada socket yang dibuka sebelum `run()`.
- `io` adalah field config, sehingga `run()` tidak menerima argumen.
- `initFramed` adalah kontrak yang berbeda, bukan wrapper kenyamanan. `HandlerFn` memiliki socket dan blocking pada read, yang tidak bisa digerakkan loop completion single-threaded. `FrameFn` hanya menerima satu payload dan membalas lewat `frameRespond`, sehingga ring bisa menjalankannya.

---

## Format Frame

`echoHandler`, frame loop blocking, dan ring worker memakai satu frame length-prefixed:

```
[ u32 payload_len, 4 bytes, big-endian (network byte order) ]
[ payload bytes, payload_len bytes ]
```

Big-endian adalah network byte order, pilihan umum untuk protokol jaringan. `zix.Uds` memakai format frame yang sama.

Kapan sebuah frame menutup koneksi:

| Jalur | Menutup saat |
| :- | :- |
| `echoHandler` | `payload_len == 0` atau `payload_len > 4096` |
| frame loop (`FrameFn` di `.ASYNC` dan `.EPOLL`) | `payload_len == 0` atau `payload_len > FRAME_MAX_PAYLOAD` (1 MiB) |
| ring worker (`FrameFn` di `.URING`) | `payload_len == 0`, `payload_len > FRAME_MAX_PAYLOAD`, atau `4 + payload_len > max_recv_buf` |

---

## Model Dispatch

| Model | Server `HandlerFn` | Server `FrameFn` | Platform |
| :- | :- | :- | :- |
| `.ASYNC` | satu accept loop, satu io task per koneksi | sama, task menjalankan frame loop | semua platform |
| `.EPOLL` | worker epoll shared-nothing, satu io task per koneksi | sama, task menjalankan frame loop | Linux |
| `.URING` | berjalan di model `.EPOLL` | satu ring io_uring per worker | Linux |
| `.IOCP`, `.KQUEUE` | ditolak | ditolak | tidak didukung `zix.Tcp` |

### ASYNC

Satu accept loop menyerahkan setiap koneksi ke io task konkuren. `workers` diabaikan.

```mermaid
flowchart TD
    A["server.run()"] --> B["resolve dan listen di ip:port"]
    B --> C["accept loop"]
    C --> D["stream = accept(io)"]
    D --> E["applyConnTimeout"]
    E --> F["group.concurrent(dispatchConn)"]
    F --> C
    F --> G["handler(stream, io) atau frame loop"]
    G --> H["stream ditutup"]
```

- Saat io tidak punya sisa konkurensi, koneksi berjalan inline di accept loop.
- Setiap koneksi memasang `TCP_NODELAY`. Balasan `FrameFn` untuk frame yang datang bersamaan keluar dalam satu write, di semua model.
- Kegagalan accept dicatat dan loop tetap menerima koneksi. Saat descriptor atau memori habis, accept berikutnya menunggu 10 ms. Listener yang di-cancel atau di-shutdown mengakhiri `run()`, dan koneksi yang masih terbuka ikut di-cancel.

### EPOLL

Shared-nothing: setiap worker memiliki satu listener `SO_REUSEPORT` dan satu epoll instance, dan kernel menyebar koneksi baru ke semua listener.

- Semua listener di-bind di `run()` sebelum worker mana pun mulai, sehingga kegagalan bind kembali dari `run()` sebagai `ZixTcp_Server_ListenFailed`.
- Worker hanya melakukan accept. Setiap koneksi yang diterima berjalan sebagai io task, sehingga koneksi panjang tidak pernah memblokir accept loop.
- `workers = 0` berarti satu worker per CPU (`std.Thread.getCpuCount`). Setiap thread worker memakai `worker_stack_size_bytes`.
- Saat descriptor atau memori habis, worker membiarkan listener-nya selama 10 ms dan koneksi yang terbuka tetap berjalan. Client yang menunggu tetap di backlog kernel. Satu baris WARN dicatat paling banyak sekali per detik per listener. `.URING` melakukan hal yang sama.
- Worker yang gagal menyiapkan loop epoll menghentikan seluruh grup, dan `run()` mengembalikan `ZixTcp_Server_SetupFailed`.

### URING (hanya jalur framed)

`HandlerFn` tidak bisa berjalan pada loop completion single-threaded, sehingga server `HandlerFn` di `.URING` berjalan di model `.EPOLL`. Server `FrameFn` berjalan native: satu ring dan satu listener `SO_REUSEPORT` per worker.

```mermaid
flowchart TD
    A["multishot accept"] --> B["recv ke buffer koneksi"]
    B --> C["parse setiap frame utuh"]
    C --> D["frame_fn(payload, fd) per frame"]
    D --> E["balasan di-stage di RespSink"]
    E --> F{"ada balasan?"}
    F -- ya --> G["satu send untuk satu batch"]
    F -- tidak --> B
    G --> B
```

- Satu koneksi bersifat half-duplex: selama send masih berjalan, tidak ada recv yang di-arm.
- Tidak ada fallback. Saat ring tidak bisa dibuat (seccomp, `RLIMIT_MEMLOCK`, kernel lama), `run()` mengembalikan `ZixTcp_Server_SetupFailed`.
- Jalur ring tidak menerapkan `recv_timeout_ms` dan `send_timeout_ms`.

---

## Siklus Hidup Server

```mermaid
flowchart TD
    A["Server.init / initFramed"] --> B{"port == 0?"}
    B -- ya --> X["ZixTcp_Server_PortNotConfigured"]
    B -- tidak --> C["server.run()"]
    C --> D{"model bisa jalan di target ini?"}
    D -- tidak --> Y["ZixTcp_Server_DispatchModelUnsupported"]
    D -- ya --> E["abaikan SIGPIPE"]
    E --> F["dispatch model: bind, accept, layani"]
    F --> G["run() kembali, resource dibebaskan"]
```

- `init` dan `initFramed` hanya memeriksa config. Tidak ada socket yang dibuka.
- `run()` melakukan bind, memulai accept loop atau worker, lalu memblokir.
- `deinit()` adalah no-op. `run()` membebaskan listener dan worker saat kembali.

---

## Siklus Hidup Koneksi

```mermaid
sequenceDiagram
    participant P as Peer
    participant S as Server
    participant T as Connection task

    P->>S: TCP connect (ip:port)
    S->>T: io task (HandlerFn atau frame loop)
    Note over S: langsung kembali ke accept

    loop frame loop
        P->>T: [u32 BE len][payload bytes]
        T->>P: [u32 BE len][reply bytes]
    end

    P->>T: koneksi ditutup
    T->>T: stream ditutup, baris conn dicatat
```

---

## Penanganan Error

`zix.Tcp.Server.Error`:

| Error | Sumber | Arti |
| :- | :- | :- |
| `ZixTcp_Server_PortNotConfigured` | varian `init` | `config.port` akhirnya 0 |
| `ZixTcp_Server_DispatchModelUnsupported` | `run()` | `config.dispatch_model` tidak bisa jalan di target ini |
| `ZixTcp_Server_Unsupported` | `run()` | model epoll atau uring tidak tersedia di target ini |
| `ZixTcp_Server_ResolveFailed` | `run()` | `config.ip` bukan alamat IP |
| `ZixTcp_Server_ListenFailed` | `run()` | bind atau listen gagal |
| `ZixTcp_Server_OutOfMemory` | `run()` | tidak ada memori untuk tabel worker (`.EPOLL`, `.URING`) |
| `ZixTcp_Server_SpawnFailed` | `run()` | thread worker tidak bisa dimulai |
| `ZixTcp_Server_SetupFailed` | `run()` | worker tidak bisa menyiapkan loop epoll atau ring io_uring |

`frameRespond` mengembalikan error frame `zix.Tcp`: `ZixTcp_Frame_BrokenPipe` saat write gagal, `ZixTcp_Frame_TooLarge` saat payload tidak muat di length prefix u32.

---

## Timeout Socket

`recv_timeout_ms` dan `send_timeout_ms` (default 0, nonaktif) mengatur `SO_RCVTIMEO` dan `SO_SNDTIMEO` di setiap koneksi yang diterima pada `.ASYNC` dan `.EPOLL`, sebelum handler berjalan. Sifatnya best effort: kernel yang menolak salah satunya tetap melayani koneksi.

---

## Override Argumen CLI

`initArgs` dan `initFramedArgs` menerapkan `--ip` dan `--port` dari argumen proses sebelum pemeriksaan port:

```zig
var server = try zix.Tcp.Server.initArgs(myHandler, .{
    .io = process.io,
    .ip = "127.0.0.1",
    .port = 9300,
    .dispatch_model = .ASYNC,
}, process.minimal.args);
```

- Argumen pertama (nama program) dilewati. Argumen yang tidak dikenal dilewati.
- Nilai `--port` yang hilang atau salah mempertahankan nilai config. Flag yang berulang memakai nilai terakhir.
- Di Windows dan WASI config dipertahankan apa adanya: iterator argumen std di sana butuh allocator.

---

## Contoh

| Berkas | Model dispatch | Port | Sasaran |
| :- | :- | :- | :- |
| `examples/tcp_server.zig` | dipilih per target (`.URING` di Linux, `.ASYNC` di tempat lain) | 9043 | `FrameFn` per-frame melalui `initFramed`, satu server untuk semua platform |

Contoh `tcp_client` yang sepadan menyusul bersama `zix.Client.Tcp`.

---

## Integrasi Logger

`ServerConfig.logger: ?*Logger = null`. Saat diisi:

- `system(level, "tcp", ...)` untuk baris listening, kegagalan setup, error accept, dan jumlah frame per worker `.URING` saat worker berhenti.
- `conn(peer, dur_ms, err)` setelah setiap koneksi ditutup di `.ASYNC` dan `.EPOLL`. `peer` adalah alamat remote (`"1.2.3.4:54321"`, atau `"-"` saat tidak bisa dibaca). `dur_ms` adalah durasi koneksi pada monotonic clock. `err` bernilai null.

Tanpa logger, baris lifecycle masuk ke `std.log`.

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

Lihat `docs/hld-logger-id.md` untuk format baris log dan detail config.

---

## Dukungan Platform

- `.ASYNC` berjalan di mana pun `std.Io.net.IpAddress` tersedia.
- `.EPOLL` dan `.URING` khusus Linux.
- `frameRespond` dan `writeAllFD` menulis ke fd dengan POSIX `write`. Dukungan Windows untuk jalur itu menunggu shim I/O Windows, yang ditunda bersama pekerjaan IOCP dan kqueue.
- `reuseport_cbpf` bersifat reserved: tidak ada model yang membacanya, field ini dipertahankan agar pemanggil lama tetap bisa di-compile.

---

###### end of hld-tcp
