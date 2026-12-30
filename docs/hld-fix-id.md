# HLD: zix.Fix

Server protokol sesi FIX 4.x. Framing tag=value yang dipisah SOH (0x01), dibangun sepenuhnya dengan Zig: tanpa C FFI, tanpa library eksternal. Engine menjawab pesan sesi sendiri (Logon, Logout, Heartbeat, TestRequest) dan menyerahkan setiap pesan aplikasi ke satu `HandlerFn` opsional, biasanya `Router` comptime. Tanpa handler, pesan aplikasi dipantulkan kembali (echo).

Client FIX tidak lagi bagian dari `zix.Fix`. Client pindah ke `zix.Client.Fix`, yang belum di-port.

---

## Status

Server sudah diimplementasi. Client belum di-port (`zix.Client.Fix`). Lihat ADR-024 untuk dasar keputusan desain awal.

---

## Tujuan

- Eksplisit daripada implisit: pola config dan dispatch model yang sama seperti `zix.Tcp`.
- Framing berbasis delimiter SOH: tanpa length prefix, batas pesan adalah field checksum (tag 10).
- Lapisan sesi bawaan: Logon, Logout, Heartbeat, dan TestRequest dijawab engine, sehingga pemanggil hanya menulis handler aplikasi.
- Tanpa alokasi heap per pesan: loop sesi, parser, builder, dan arena handler memakai buffer stack.
- `.ASYNC` di semua platform, `.EPOLL` dan `.URING` di Linux. `run()` menolak model yang tidak bisa dijalankan target dengan `ZixFix_Server_DispatchModelUnsupported`, sebelum ada yang di-bind.
- `io: std.Io` adalah field config, sehingga `run()` tidak menerima argumen.

---

## Struktur Berkas

```
src/zix/tcp/fix
|
|___/dispatch
|   |___UringWorker.zig      (satu ring io_uring: accept, recv, pass sesi, send, timer heartbeat)
|   |___async.zig            (.ASYNC: satu accept loop, satu io task per sesi)
|   |___epoll.zig            (.EPOLL: worker epoll shared-nothing)
|   |___uring.zig            (.URING: bind, spawn, dan join ring worker)
|
|___Answer.zig               (satu balasan engine: bytes, flag close, label log)
|___BuildField.zig           (satu field keluar)
|___Config.zig               (config server, di-export sebagai ServerConfig)
|___ConnArgs.zig             (yang dibutuhkan satu koneksi yang diterima)
|___Context.zig              (identitas sesi, helper deadline, arena handler)
|___Field.zig                (satu field hasil parse)
|___Fix.zig                  (namespace: zix.Fix)
|___Request.zig              (view field zero-copy)
|___RespSink.zig             (buffer balasan coalescing untuk jalur ring)
|___Response.zig             (builder balasan, sendMessage)
|___RingResult.zig           (satu pass ring: consumed, close, served)
|___ServeOpts.zig            (knob layanan per koneksi)
|___Server.zig               (Server: init, gate model, run)
|___Session.zig              (state sesi per koneksi: sequence, CompID peer, heartbeat)
|___admin.zig                (jawaban Logon, Logout, Heartbeat, TestRequest, echo, idle)
|___builder.zig              (buildMessage)
|___checksum.zig             (computeChecksum, verifyChecksum)
|___clock.zig                (wallClockNs, monotonicMs)
|___connection.zig           (melayani satu koneksi yang diterima)
|___handler.zig              (HandlerFn, Reject saat handler error)
|___log.zig                  (baris lifecycle ke logger atau std.log)
|___msg_type.zig             (konstanta MsgType)
|___parser.zig               (findMessageEnd, parseFields, getField)
|___ring.zig                 (processRing, heartbeatTick)
|___router.zig               (Route, Router)
|___serve.zig                (serveConn, loop sesi blocking)
|___tag.zig                  (enum Tag)
|___wire.zig                 (SOH, VERSION, MAX_FIELDS, MAX_MSG_SIZE)
|___writer.zig               (jalur tulis fd, tl_resp_sink)
```

Export dari `src/zix/lib.zig`:

```zig
pub const Fix = @import("tcp/fix/Fix.zig");
```

---

## API Publik

| Simbol | Tipe | Deskripsi |
| :- | :- | :- |
| `zix.Fix.Server` | struct | `init(handler, config)`, lalu `run()` dan `deinit()`. `handler: ?HandlerFn`, biasanya `Router(&routes).dispatch`. `null` mempertahankan mode echo. Field: `config`, `handler` |
| `zix.Fix.ServerConfig` | struct | Lihat Field Konfigurasi Server di bawah |
| `zix.Fix.DispatchModel` | enum(u8) | Enum model bersama: `ASYNC=0`, `EPOLL=1`, `URING=2`, `IOCP=3`, `KQUEUE=4`. FIX menjalankan `ASYNC`, `EPOLL`, dan `URING` |
| `zix.Fix.ServeOpts` | struct | `logger`, `default_heartbeat_secs`, `heartbeat_timeout_ms`, `conn_timeout_ms`, `handler_timeout_ms`, `handler`: knob untuk `serveConn` |
| `zix.Fix.serveConn` | fn | `serveConn(stream, io, comp_id, opts) Error!void`: melayani satu sesi di stream yang sudah diterima, lalu menutupnya |
| `zix.Fix.HandlerFn` | tipe | `*const fn (req: *Request, res: *Response, ctx: *Context) anyerror!void` (trio request) |
| `zix.Fix.Route` | struct | `msg_type: []const u8`, `handler: HandlerFn`, `timeout_ms: u32 = 0` |
| `zix.Fix.Router(routes)` | fn comptime | Mengembalikan tipe dengan `route_slice` dan `dispatch(req, res, ctx) anyerror!void`, cocok dengan `HandlerFn` |
| `zix.Fix.Request` | struct | `fields: []const Field`, `getField(tag) ?[]const u8`: view zero-copy atas pesan yang diterima |
| `zix.Fix.Response` | struct | `sendMessage(msg_type, extra) Error!void`: membangun satu pesan dengan MsgSeqNum berikutnya lalu menulisnya ke peer |
| `zix.Fix.Context` | struct | `sender_comp_id`, `target_comp_id`, `deadline_ns`, `io`, `allocator` (arena stack 4 KiB). Method: `withTimeout`, `setTimeout`, `withDeadline`, `isExpired`, `timedOut` |
| `zix.Fix.Tag` | enum(u16) | Enum non-exhaustive berisi 55 nomor tag standar FIX 4.x. `@enumFromInt` mencakup tag kustom |
| `zix.Fix.MsgType` | namespace | 44 konstanta string compile-time untuk MsgType (tag 35). Lihat Konstanta MsgType |
| `zix.Fix.Field` | struct | `tag: Tag`, `value: []const u8`: slice zero-copy ke buffer terima |
| `zix.Fix.BuildField` | struct | `tag: Tag`, `value: []const u8`: input untuk `buildMessage` |
| `zix.Fix.SOH` | u8 | `0x01`: pemisah field |
| `zix.Fix.VERSION` | []const u8 | `"FIX.4.2"` |
| `zix.Fix.MAX_FIELDS` | usize | 64: jumlah field maksimum yang di-parse per pesan |
| `zix.Fix.MAX_MSG_SIZE` | usize | 8192: jumlah byte maksimum per pesan |
| `zix.Fix.findMessageEnd` | fn | Indeks satu setelah SOH yang mengakhiri pesan utuh pertama, atau null |
| `zix.Fix.parseFields` | fn | `parseFields(buf, out) Error!usize`: mengisi `out` dengan field zero-copy |
| `zix.Fix.getField` | fn | Nilai field pertama dengan `Tag` yang diberikan, atau null |
| `zix.Fix.computeChecksum` | fn | Jumlah byte mod 256 |
| `zix.Fix.verifyChecksum` | fn | True saat tag 10 cocok dengan byte sebelumnya |
| `zix.Fix.buildMessage` | fn | `buildMessage(out, sender, target, seq, msg_type, extra) Error!usize`: membangun pesan lengkap ke `out` |
| `zix.Fix.wallClockNs` | fn | Wall clock dalam nanodetik sejak Unix epoch, basis `deadline_ns` (`RtlGetSystemTimePrecise` di Windows) |

Dihapus dari surface lama:

| Simbol lama | Sekarang |
| :- | :- |
| `zix.Fix.Client`, `zix.Fix.ClientConfig` | `zix.Client.Fix`, `zix.Client.Fix.Config` (belum di-port) |

---

## Field Konfigurasi Server

| Field | Default | Deskripsi |
| :- | :- | :- |
| `io` | wajib | Backend Io. Disediakan pemanggil, harus hidup lebih lama dari server |
| `ip` | wajib | Alamat bind |
| `port` | wajib | Port bind. Harus bukan nol, `init` menolak 0 |
| `comp_id` | wajib | SenderCompID server (tag 49) |
| `dispatch_model` | wajib | `.ASYNC`, `.EPOLL`, atau `.URING`. `.EPOLL` dan `.URING` khusus Linux, `.IOCP` dan `.KQUEUE` ditolak |
| `kernel_backlog` | 1024 | Backlog listen TCP |
| `workers` | 0 | Jumlah worker `.EPOLL` dan `.URING`, 0 = jumlah CPU yang boleh dipakai proses ini. Diabaikan `.ASYNC` |
| `worker_stack_size_bytes` | 512 KiB | Stack setiap thread worker `.EPOLL` dan `.URING`. Di `.URING` handler berjalan di stack ini |
| `reuseport_cbpf` | false | Steering `SO_ATTACH_REUSEPORT_CBPF` di `.EPOLL` dan `.URING`: koneksi baru masuk ke worker yang di-pin ke CPU penerima. Kernel yang menolaknya tetap memakai hash default dan baris WARN dicatat |
| `uring_send_buf_size` | 64 KiB | Buffer kirim per koneksi di `.URING`. Balasan yang lebih besar melewati buffer dan ditulis langsung |
| `uring_max_conns_per_worker` | 65536 | Jumlah koneksi maksimum yang dilacak satu worker `.URING` (tabel slot berindeks fd). Koneksi melewati batas ditutup |
| `default_heartbeat_secs` | 30 | HeartBtInt (tag 108) yang dikirim di balasan Logon saat peer tidak mengirimnya |
| `heartbeat_timeout_ms` | 0 | 0 = mati. Setelah diam selama ini, sesi yang sudah logon menerima TestRequest (35=1). Satu interval diam berikutnya mengirim Logout (35=5) lalu menutup. Sebelum Logon, diam menutup tanpa pesan di `.ASYNC` dan `.EPOLL` |
| `conn_timeout_ms` | 0 | 0 = mati. Hanya dipakai saat `heartbeat_timeout_ms` bernilai 0: diam selama ini menutup koneksi, tanpa TestRequest. `.URING` tidak menerapkannya |
| `handler_timeout_ms` | 0 | 0 = tanpa batas. Mengisi `Context.deadline_ns` sebelum handler berjalan. `Route.timeout_ms` hanya bisa memperketatnya |
| `logger` | null | Logger opsional untuk baris lifecycle dan satu baris `session()` per pesan |

---

## Ikhtisar Protokol

FIX (Financial Information eXchange) 4.x memakai SOH (0x01) sebagai pemisah field. Setiap field berbentuk `tag=value\x01`. Pesan dimulai di tag 8 (BeginString) dan berakhir dengan tag 10 (CheckSum) ditambah SOH penutup. Logon dari `CLIENT` ke `ZIX`:

```
8=FIX.4.2\x019=48\x0135=A\x0149=CLIENT\x0156=ZIX\x0134=1\x0152=20260520-00:00:00\x0110=196\x01
```

Tag standar utama:

| Tag | Nama | Peran |
| :- | :- | :- |
| 8 | BeginString | Selalu `FIX.4.2` di implementasi ini |
| 9 | BodyLength | Jumlah byte dari tag 35 sampai SOH sebelum tag 10 |
| 35 | MsgType | `A` Logon, `5` Logout, `0` Heartbeat, `1` TestRequest, `D` NewOrderSingle, dan seterusnya |
| 49 | SenderCompID | Identitas pihak pengirim |
| 56 | TargetCompID | Identitas pihak penerima |
| 34 | MsgSeqNum | Nomor urut per sesi, mulai dari 1 |
| 52 | SendingTime | Tetap `20260520-00:00:00` di pesan yang dibangun, byte yang sama dengan tree lama |
| 10 | CheckSum | Jumlah byte pesan sebelum tag 10, mod 256, tiga digit desimal |

---

## Enum Tag

Nomor tag FIX dikirim sebagai integer ASCII (`35`, `49`, `108`). Membaca literal angka butuh hafal spesifikasi FIX, jadi `zix.Fix.Tag` adalah `enum(u16)` non-exhaustive yang memberi nama nomor standar. Format wire tidak berubah.

```zig
pub const Tag = enum(u16) {
    MsgType = 35,
    SenderCompID = 49,
    TargetCompID = 56,
    MsgSeqNum = 34,
    HeartBtInt = 108,
    // ... total 55 tag
    _, // u16 apa pun adalah nilai Tag yang valid
};
```

Member-nya PascalCase dengan sengaja: namanya persis nama field FIX.

### Tag yang dicakup

Lapisan sesi: `BeginString` (8), `BodyLength` (9), `CheckSum` (10), `MsgSeqNum` (34), `MsgType` (35), `SenderCompID` (49), `SenderSubID` (50), `SendingTime` (52), `TargetCompID` (56), `TargetSubID` (57), `PossDupFlag` (43), `PossResend` (97), `EncryptMethod` (98), `HeartBtInt` (108), `TestReqID` (112), `OrigSendingTime` (122), `GapFillFlag` (123), `LastMsgSeqNumProcessed` (369).

Order dan eksekusi: `Account` (1), `AvgPx` (6), `ClOrdID` (11), `CumQty` (14), `Currency` (15), `ExecID` (17), `ExecTransType` (20), `HandlInst` (21), `LastPx` (31), `LastShares` (32), `OrderID` (37), `OrderQty` (38), `OrdStatus` (39), `OrdType` (40), `OrigClOrdID` (41), `Price` (44), `RefSeqNum` (45), `Side` (54), `StopPx` (99), `TimeInForce` (59), `TransactTime` (60), `ExecType` (150), `LeavesQty` (151).

Instrumen: `SecurityID` (48), `SecurityIDSource` (22), `Symbol` (55), `Text` (58), `ExDestination` (100), `SecurityType` (167), `MaturityMonthYear` (200), `SecurityExchange` (207), `TradeDate` (75).

Jumlah repeating group: `NoRelatedSym` (146), `NoMDEntries` (268), `NoPartyIDs` (453), `NoUnderlyings` (539), `NoLegs` (555).

### Cara penggunaan

Membaca field berdasarkan nama:

```zig
const msgtype = zix.Fix.getField(fields, .MsgType) orelse return;
const sender = zix.Fix.getField(fields, .SenderCompID) orelse "";
const seq_text = zix.Fix.getField(fields, .MsgSeqNum) orelse "0";
```

Membangun pesan dengan field bernama:

```zig
try res.sendMessage(zix.Fix.MsgType.NewOrderSingle, &[_]zix.Fix.BuildField{
    .{
        .tag = .ClOrdID,
        .value = "ORD-001",
    },
    .{
        .tag = .Symbol,
        .value = "AAPL",
    },
    .{
        .tag = .Side,
        .value = "1",
    },
});
```

### Tag kustom dan ekstensi

Setiap `u16` adalah `Tag` yang valid. `@enumFromInt` memberi nama tag yang tidak terdaftar:

```zig
const custom: zix.Fix.Tag = @enumFromInt(9001);
const extra = [_]zix.Fix.BuildField{
    .{
        .tag = custom,
        .value = "custom-data",
    },
};
```

`parseFields` mengubah setiap integer wire menjadi `Tag`, jadi tag kustom yang diterima tidak perlu dikonversi.

### Pertimbangan

- Tipe dasarnya `u16`, sama dengan `Field.tag` dan `BuildField.tag`. Tidak ada biaya runtime dibanding `u16` mentah.
- Tag tidak dikenal dari wire tetap bisa dibandingkan dengan `==` dan dicetak sebagai integernya.
- Enum ini tidak memvalidasi nilai tag atau aturan versi FIX. Pemeriksaan semantik tetap tanggung jawab aplikasi.
- `getField` menerima `Tag`, jadi literal integer mentah tidak bisa di-compile. Pakai namanya atau `@enumFromInt(n)`.

---

## Lapisan Sesi

Engine menjawab pesan sesi sendiri. Setiap pesan keluar memakai MsgSeqNum berikutnya dari sesi, mulai dari 1.

| MsgType (tag 35) | Aksi server |
| :- | :- |
| `A` (Logon) | Menyimpan SenderCompID peer, membalas Logon dengan CompID ditukar, `EncryptMethod` 0, dan HeartBtInt peer (atau `default_heartbeat_secs`) |
| `5` (Logout) | Membalas Logout, lalu menutup |
| `0` (Heartbeat) | Membalas Heartbeat, mempertahankan TestReqID bila peer mengirimnya |
| `1` (TestRequest) | Membalas Heartbeat dengan TestReqID |
| lainnya, handler diisi, setelah Logon | Menjalankan handler. Pesan yang tidak dijawab handler tidak mendapat apa pun |
| lainnya, handler diisi, sebelum Logon | Echo, sama seperti tanpa handler |
| lainnya, tanpa handler | Memantulkan body kembali dengan header sesi baru |

Sesi ditutup tanpa balasan saat checksum salah, pesan tanpa MsgType, field rusak (tag bukan angka, atau lebih dari `MAX_FIELDS` field), dan SenderCompID Logon lebih dari 64 byte.

### Heartbeat dan idle timeout

| Pengaturan | Perilaku |
| :- | :- |
| `heartbeat_timeout_ms` > 0, sudah logon | diam satu interval mengirim TestRequest, diam interval berikutnya mengirim Logout lalu menutup |
| `heartbeat_timeout_ms` > 0, sebelum Logon | diam satu interval menutup tanpa pesan (`.ASYNC` dan `.EPOLL`) |
| `heartbeat_timeout_ms` = 0, `conn_timeout_ms` > 0 | diam selama `conn_timeout_ms` menutup tanpa pesan (`.ASYNC` dan `.EPOLL`) |
| keduanya 0 | tanpa timer, sesi menunggu peer |

Di `.URING` satu timer per worker memeriksa setiap sesi yang sudah logon setiap `heartbeat_timeout_ms`, jadi sesi bisa diam sampai dua interval sebelum TestRequest. Sesi yang tidak pernah logon tidak di-timeout di ring.

---

## Konstanta MsgType

Nilai MsgType FIX (tag 35) adalah string ASCII, bukan integer. `zix.Fix.MsgType` berisi 44 konstanta string compile-time yang mencakup FIX 4.0 sampai 4.4. Pakai konstanta ini, bukan literal string mentah.

```zig
// Sesi
zix.Fix.MsgType.Heartbeat                   // "0"
zix.Fix.MsgType.TestRequest                 // "1"
zix.Fix.MsgType.ResendRequest               // "2"
zix.Fix.MsgType.Reject                      // "3"
zix.Fix.MsgType.SequenceReset               // "4"
zix.Fix.MsgType.Logout                      // "5"
zix.Fix.MsgType.Logon                       // "A"

// Aplikasi (satu karakter)
zix.Fix.MsgType.ExecutionReport             // "8"
zix.Fix.MsgType.OrderCancelReject           // "9"
zix.Fix.MsgType.IOIAcknowledgement          // "6"
zix.Fix.MsgType.IOI                         // "C"
zix.Fix.MsgType.NewOrderSingle              // "D"
zix.Fix.MsgType.NewOrderList                // "E"
zix.Fix.MsgType.OrderCancelRequest          // "F"
zix.Fix.MsgType.OrderCancelReplaceRequest   // "G"
zix.Fix.MsgType.OrderStatusRequest          // "H"
zix.Fix.MsgType.Allocation                  // "J"
// ... dan lainnya (Quote, MarketData*, Security*, TradingSession*, dan seterusnya)

// Aplikasi (dua karakter, FIX 4.3 dan 4.4)
zix.Fix.MsgType.TradeCaptureReport          // "AE"
zix.Fix.MsgType.OrderMassStatusRequest      // "AF"
```

---

## Router dan Dispatch Pesan Aplikasi

Route dibungkus dengan `zix.Fix.Router(&routes)` dan `.dispatch` dilewatkan ke `zix.Fix.Server.init`. Pesan sesi tidak pernah sampai ke router.

```zig
const Routes = zix.Fix.Router(&[_]zix.Fix.Route{
    .{
        .msg_type = zix.Fix.MsgType.NewOrderSingle,
        .handler = handleNewOrder,
        .timeout_ms = 500,
    },
    .{
        .msg_type = zix.Fix.MsgType.OrderCancelRequest,
        .handler = handleCancel,
        .timeout_ms = 500,
    },
});

var server = try zix.Fix.Server.init(Routes.dispatch, .{
    .io = process.io,
    .ip = "0.0.0.0",
    .port = 9053,
    .comp_id = "BROKER",
    .dispatch_model = .ASYNC,
    .conn_timeout_ms = 60_000,
    .handler_timeout_ms = 200,
});
defer server.deinit();

try server.run();
```

`Server.init` menerima `handler: ?HandlerFn`. `null` mempertahankan mode echo.

### HandlerFn

```zig
fn handleNewOrder(
    req: *zix.Fix.Request,
    res: *zix.Fix.Response,
    ctx: *zix.Fix.Context,
) anyerror!void {
    if (ctx.isExpired()) return;

    const symbol = req.getField(.Symbol) orelse return;

    try res.sendMessage(zix.Fix.MsgType.ExecutionReport, &[_]zix.Fix.BuildField{
        .{
            .tag = .Symbol,
            .value = symbol,
        },
        .{
            .tag = .OrdStatus,
            .value = "0",
        },
    });
}
```

### Request, Response, Context

| Tipe | Member |
| :- | :- |
| `Request` | `fields: []const Field`, `getField(tag) ?[]const u8` (view zero-copy atas field yang diterima) |
| `Response` | `sendMessage(msg_type, extra)`: membangun dengan CompID ditukar dan MsgSeqNum berikutnya, lalu menulis. Tidak bergantung pada `Context` |
| `Context` | `sender_comp_id`, `target_comp_id` (identitas sesi), `deadline_ns: ?u64` (deadline wall-clock absolut dalam nanodetik, null = tidak ada), `io`, `allocator` (`FixedBufferAllocator` 4 KiB di stack, tanpa panggilan heap), serta `withTimeout`, `setTimeout`, `withDeadline`, `isExpired()`, `timedOut()` |

### Override Deadline

```zig
ctx.deadline_ns = zix.Fix.wallClockNs() + 2 * std.time.ns_per_s; // perpanjang ke 2 s
ctx.deadline_ns = null; // matikan
// atau dengan helper: ctx.setTimeout(2_000) dan ctx.withDeadline(deadline_ns)
```

Deadline bersifat kooperatif: engine mengisinya, handler memeriksa `isExpired()`.

### Router (comptime)

`Router(routes)` membangun `dispatch` yang cocok dengan `HandlerFn`. Tabel route adalah argumen comptime dan loop pencocokan di-unroll dengan `inline for`.

`dispatch` membaca MsgType dengan `req.getField(.MsgType)`, memilih route pertama yang cocok, memperketat `ctx.deadline_ns` dengan `Route.timeout_ms` bila diisi (deadline server yang lebih ketat dipertahankan), lalu memanggil handler route. Pesan tanpa MsgType atau tanpa route yang cocok diabaikan. Lewatkan `Routes.dispatch` ke `Server.init`, atau panggil langsung saat menjalankan `serveConn` secara manual.

---

## Kebijakan Error Handler

Handler mengembalikan `anyerror!void`, dan `res.sendMessage` mengembalikan error union, sehingga proses build dan tulis sama-sama bisa dilaporkan.

| Kondisi | Yang dikirim engine |
| :- | :- |
| handler mengembalikan error tanpa mengirim apa pun | Reject (35=3) dengan `RefSeqNum` (tag 45) dari pesan yang gagal dan `Text` (tag 58) `handler error` |
| handler mengembalikan error setelah mengirim pesan | tidak ada, pesan yang sudah dikirim tetap menjadi jawaban |
| handler menangkap error sendiri | tidak ada, handler memiliki jawabannya |

`res.sendMessage` melaporkan:

- `ZixFix_Response_MessageTooLarge` saat pesan yang dibangun tidak muat di `MAX_MSG_SIZE`.
- `ZixFix_Response_BrokenPipe` saat peer sudah tidak ada.

`try` adalah cara mencapai Reject di atas. Handler yang ingin jawaban lain memakai catch:

```zig
fn handleNewOrder(
    req: *zix.Fix.Request,
    res: *zix.Fix.Response,
    ctx: *zix.Fix.Context,
) anyerror!void {
    _ = ctx;

    // try: kegagalan di sini dijawab dengan Reject yang membawa RefSeqNum
    const filled = try matchOrder(req);

    // catch: jawabannya milik handler, engine tidak menambah apa pun
    res.sendMessage(zix.Fix.MsgType.ExecutionReport, filled.fields) catch {
        try res.sendMessage(zix.Fix.MsgType.OrderCancelReject, filled.reject_fields);
    };
}
```

Reject tidak pernah dikirim di atas pesan yang sudah dikirim handler: bagi counterparty itu terbaca sebagai dua jawaban yang bertentangan untuk satu pesan.

---

## Format Frame

FIX memakai framing delimiter (SOH = 0x01), bukan length prefix. `serveConn` membaca ke satu buffer 16 KiB (`MAX_MSG_SIZE * 2`) dengan satu fill ter-buffer per read dan menjalankan `findMessageEnd` atas byte yang ter-buffer. Setiap pesan utuh dijawab, lalu dibuang dari depan buffer, sehingga pesan pipelined dan pesan berikutnya yang belum lengkap tetap tersimpan. `TCP_NODELAY` dipasang di setiap sesi, sehingga balasan untuk satu batch pipelined tidak ditahan sampai client meng-ack yang pertama.

```
buffer baca:  [pesan utuh][pesan berikutnya atau sebagian][kosong]
               dijawab, lalu dibuang
```

Buffer yang penuh tanpa akhir pesan mengakhiri sesi dengan `ZixFix_Serve_MessageTooLarge`. Worker `.URING` memakai buffer terima 64 KiB per koneksi dan menutup koneksi pada kasus yang sama.

---

## Model Dispatch

| Model | Worker | Platform |
| :- | :- | :- |
| `.ASYNC` | satu accept loop, satu io task per sesi | semua platform |
| `.EPOLL` | worker epoll shared-nothing, satu io task per sesi | Linux |
| `.URING` | worker io_uring shared-nothing, sesi berjalan di ring | Linux |
| `.IOCP`, `.KQUEUE` | ditolak | tidak didukung `zix.Fix` |

### ASYNC

Satu accept loop menyerahkan setiap koneksi ke io task konkuren yang menjalankan `serveConn`. `workers` diabaikan.

```mermaid
flowchart TD
    A["server.run()"] --> B["resolve dan listen di ip:port"]
    B --> C["accept loop"]
    C --> D["stream = accept(io)"]
    D --> E["group.concurrent(dispatchConn)"]
    E --> C
    E --> F["serveConn(stream, io, comp_id, opts)"]
    F --> G["stream ditutup"]
```

- Saat io tidak punya sisa konkurensi, sesi berjalan inline di accept loop.
- Kegagalan accept dicatat dan loop tetap menerima koneksi. Saat descriptor atau memori habis, accept berikutnya menunggu 10 ms. Listener yang di-cancel atau di-shutdown mengakhiri `run()`, dan sesi yang masih terbuka ikut di-cancel.

### EPOLL

Shared-nothing: setiap worker memiliki satu listener `SO_REUSEPORT` dan satu epoll instance, dan di-pin ke slot CPU-nya (core fisik lebih dulu).

- Semua listener di-bind di `run()` sebelum worker mana pun mulai, sehingga kegagalan bind kembali dari `run()` sebagai `ZixFix_Server_ListenFailed`.
- Worker hanya melakukan accept. Setiap koneksi yang diterima menjalankan `serveConn` sebagai io task.
- `reuseport_cbpf` memasang CPU steering ke grup listener.
- Saat descriptor atau memori habis, worker membiarkan listener-nya selama 10 ms dan sesi yang terbuka tetap berjalan. Client yang menunggu tetap di backlog kernel. Satu baris WARN dicatat paling banyak sekali per detik per listener. `.URING` melakukan hal yang sama.
- Worker yang gagal menyiapkan loop epoll menghentikan seluruh grup, dan `run()` mengembalikan `ZixFix_Server_SetupFailed`.

### URING

Satu ring dan satu listener `SO_REUSEPORT` per worker, di-pin seperti `.EPOLL`. Sesi berjalan di ring: worker menerima ke buffer koneksi, menjawab setiap pesan utuh, dan mengirim balasan satu batch sekaligus.

```mermaid
flowchart TD
    A["multishot accept"] --> B["recv ke buffer koneksi"]
    B --> C["processRing: jawab setiap pesan utuh"]
    C --> D["balasan di-stage di RespSink"]
    D --> E{"ada balasan?"}
    E -- ya --> F["satu send untuk satu batch"]
    E -- tidak --> B
    F --> B
    T["timer heartbeat"] --> H["heartbeatTick per sesi"]
    H --> I["TestRequest, lalu Logout dan shutdown"]
```

- Satu koneksi bersifat half-duplex: selama send masih berjalan, tidak ada recv yang di-arm.
- Handler berjalan di thread worker, sehingga handler yang lambat menunda setiap sesi di worker itu.
- Tidak ada fallback. Saat ring tidak bisa dibuat (seccomp, `RLIMIT_MEMLOCK`, kernel lama), `run()` mengembalikan `ZixFix_Server_SetupFailed`.
- `conn_timeout_ms` tidak diterapkan di ring.

---

## Siklus Hidup Server

```mermaid
flowchart TD
    A["Server.init(handler, config)"] --> B{"port == 0?"}
    B -- ya --> X["ZixFix_Server_PortNotConfigured"]
    B -- tidak --> C["server.run()"]
    C --> D{"model bisa jalan di target ini?"}
    D -- tidak --> Y["ZixFix_Server_DispatchModelUnsupported"]
    D -- ya --> E["abaikan SIGPIPE"]
    E --> F["dispatch model: bind, accept, layani"]
    F --> G["run() kembali, resource dibebaskan"]
```

- `init` hanya memeriksa config. Tidak ada socket yang dibuka.
- `run()` melakukan bind, memulai accept loop atau worker, lalu memblokir.
- `deinit()` adalah no-op. `run()` membebaskan listener dan worker saat kembali.

---

## Penanganan Error

`zix.Fix.Server.Error`:

| Error | Sumber | Arti |
| :- | :- | :- |
| `ZixFix_Server_PortNotConfigured` | `init` | `config.port` bernilai 0 |
| `ZixFix_Server_DispatchModelUnsupported` | `run()` | `config.dispatch_model` tidak bisa berjalan di target ini |
| `ZixFix_Server_Unsupported` | `run()` | model epoll atau uring tidak tersedia di target ini |
| `ZixFix_Server_ResolveFailed` | `run()` | `config.ip` bukan alamat IP |
| `ZixFix_Server_ListenFailed` | `run()` | bind atau listen gagal |
| `ZixFix_Server_OutOfMemory` | `run()` | tidak ada memori untuk tabel worker (`.EPOLL`, `.URING`) |
| `ZixFix_Server_SpawnFailed` | `run()` | thread worker tidak bisa dimulai |
| `ZixFix_Server_SetupFailed` | `run()` | worker tidak bisa menyiapkan loop epoll atau ring io_uring |

Error set publik lain:

| Fungsi | Error |
| :- | :- |
| `parseFields` | `ZixFix_Parser_BadTag` (tag yang bukan u16), `ZixFix_Parser_TooManyFields` (field lebih banyak dari `out`) |
| `buildMessage` | `ZixFix_Builder_MessageTooLarge` (pesan tidak muat di `out` atau `MAX_MSG_SIZE`) |
| `Response.sendMessage` | `ZixFix_Response_MessageTooLarge`, `ZixFix_Response_BrokenPipe` |
| `serveConn` | `ZixFix_Serve_MessageTooLarge`, `ZixFix_Serve_WriteFailed`, `ZixFix_Serve_CompIdTooLong` |

---

## Contoh

| Berkas | Dispatch model | Port | Sasaran |
| :- | :- | :- | :- |
| `examples/fix_server.zig` | dipilih per target (`.URING` di Linux, `.ASYNC` di tempat lain) | 9048 | mode echo, satu server untuk semua platform |
| `examples/fix_server_trading.zig` | `.ASYNC` | 9053 | router untuk NewOrderSingle dan OrderCancelRequest, satu baris JSON per order di `orders.jsonl`, logger, timeout |

Build keduanya dengan `zig build zix-example-fix`. Contoh client (`fix_client`, `fix_client_raw`, `fix_client_trading`) hadir bersama `zix.Client.Fix`.

---

## Integrasi Logger

`ServerConfig.logger: ?*Logger = null`. Saat diisi:

- `system(level, "fix", ...)` untuk baris listening, kegagalan setup, error accept, `reuseport_cbpf` yang ditolak, dan hitungan per worker saat worker berhenti (koneksi yang diterima di `.EPOLL`, pesan yang dilayani di `.URING`).
- `session(msg_type, sender, target, seq, state)` setelah setiap pesan. `state` adalah `Logon`, `Logout`, `Heartbeat`, `TestRequest`, `msg` (echo), atau `dispatch` (handler).

Tanpa logger, baris lifecycle masuk ke `std.log` dan baris `session()` dilewati.

```zig
var logger = try zix.Logger.init(std.heap.smp_allocator, .{
    .console = .ALWAYS,
});
defer logger.deinit();

var server = try zix.Fix.Server.init(null, .{
    .io = process.io,
    .ip = "127.0.0.1",
    .port = 9048,
    .comp_id = "ZIX",
    .dispatch_model = .ASYNC,
    .logger = &logger,
});
```

Lihat `docs/hld-logger-id.md` untuk format baris log dan detail config.

---

## Dukungan Platform

- `.ASYNC` berjalan di mana pun `std.Io.net.IpAddress` tersedia.
- `.EPOLL` dan `.URING` khusus Linux.
- Di Windows, heartbeat dan idle timeout turun menjadi read yang memblokir: menunggu kesiapan socket butuh shim I/O Windows, yang ditunda bersama pekerjaan IOCP dan kqueue. Sesi di sana tetap dilayani.

---

###### end of hld-fix
