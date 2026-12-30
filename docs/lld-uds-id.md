# LLD: zix.Uds

Detail implementasi internal. Untuk alasan desain lihat [`docs/hld-uds-id.md`](hld-uds-id.md) dan ADR-010.

---

## Server.zig, serve.zig, handler.zig

### Record server

```zig
// Server.zig, diekspor sebagai zix.Uds.Server
config: Config,
handler: *const HandlerFn,

pub fn init(comptime handler: HandlerFn, config: Config) Error!Self   // PathEmpty, Unsupported
pub fn deinit(self: *Self) void                                       // no-op, run() membebaskan semuanya
pub fn run(self: *const Self) Error!void                              // MaxRecvBufZero, PathInvalid, ListenFailed
```

Default echo bawaan adalah `zix.Uds.echoHandler` publik, dilewatkan secara eksplisit ke `init`.

### run()

`Server.run()` memeriksa `max_recv_buf`, mengabaikan SIGPIPE, lalu memanggil `serve.run`:

```
1. unlink config.path (abaikan error, bersihkan socket stale)
2. UnixAddress.init(config.path)                         <- PathInvalid
3. address.listen(io, .{ .kernel_backlog })              <- ListenFailed
4. defer: server.deinit(io) + unlink config.path
5. connections: std.Io.Group, connections.cancel(io) saat run() kembali
6. loop accept:
       stream = server.accept(io)
           Canceled, SocketNotListening -> return
           error lain                   -> log WARN, accept lagi (setelah 10 ms bila
                                           descriptor atau memori habis)
       applyConnTimeout(stream.socket.handle, config.recv_timeout_ms, config.send_timeout_ms)
       connections.concurrent(io, dispatchConn, args), atau inline saat concurrency habis
```

Satu thread melakukan accept. `applyConnTimeout` memasang `SO_RCVTIMEO` / `SO_SNDTIMEO` per koneksi (no-op saat keduanya 0). `dispatchConn` mencatat "connection accepted" saat logger diset, lalu memanggil handler. Task di dalam group membebaskan resource-nya saat selesai.

### echoHandler()

```
defer stream.close(io)
loop:
    baca header 4-byte (loop sampai 4 byte diterima)
    len = readInt(u32, &hdr, .big)
    if len > payload_buf.len (4096): return  // terlalu besar, tutup koneksi
    baca len byte payload
    tulis hdr + payload kembali (echo)
    flush
```

Hanya menggunakan stack buffer (tidak ada alokasi heap di dalam `echoHandler`).

---

## client.zig

Bagian ini menjelaskan client 0.5.x. Client itu pindah ke `zix.Client.Uds` dan belum ada di 0.6.x.

### UdsClient

```zig
pub const UdsClient = struct {
    stream: std.Io.net.Stream,
    config: UdsClientConfig,

    pub fn connect(config: UdsClientConfig, io: std.Io) !Self
    pub fn deinit(self: *Self, io: std.Io) void   // calls stream.close(io)
    pub fn sendMsg(self: *Self, io: std.Io, msg: []const u8) !void
    pub fn recvMsg(self: *Self, io: std.Io, buf: []u8) ![]u8
};
```

### sendMsg()

```
jika config.send_timeout_ms > 0:
    poll(fd, POLLOUT, config.send_timeout_ms) -> error.ZixSendTimeout saat 0 ready   // SO_SNDTIMEO tidak dipakai: std.Io.Threaded panic pada EAGAIN
tulis [u32 len, BE][payload]
flush
```

Stack write buffer (4096 byte). Blokir sampai frame terkirim.

### recvMsg()

```
jika config.recv_timeout_ms > 0:
    poll(fd, POLLIN, config.recv_timeout_ms) -> error.ZixRecvTimeout saat 0 ready   // SO_RCVTIMEO tidak dipakai: std.Io.Threaded panic pada EAGAIN
baca header 4-byte (loop sampai 4 byte)
len = readInt(u32, &hdr, .big)
if len > buf.len: return error.ZixMessageTooLarge
baca len byte payload ke dalam buf[0..len]
return buf[0..len]
```

Stack read buffer (4096 byte). Mengembalikan slice ke dalam `buf` milik pemanggil.

---

## Config.zig

```zig
pub const ServerConfig = struct {
    io:              std.Io,
    allocator:       std.mem.Allocator,  // unused in current impl: reserved for future extensions
    path:            []const u8,
    kernel_backlog:  u31   = 128,
    max_recv_buf:    usize = 4096,
    recv_timeout_ms: u32   = 0,
    send_timeout_ms: u32   = 0,
    logger:          ?*Logger = null,
};

pub const UdsClientConfig = struct {
    path:            []const u8,
    recv_timeout_ms: u32 = 0,
    send_timeout_ms: u32 = 0,
};
```

`allocator` ada di `ServerConfig` untuk konsistensi API dengan `zix.Udp.ServerConfig` dan untuk mengakomodasi ekstensi di masa depan (misalnya connection pool, alokasi per-koneksi). Implementasi saat ini tidak melakukan alokasi heap: semua buffer bersifat stack-local di dalam handler.

`recv_timeout_ms` / `send_timeout_ms` menyetel `SO_RCVTIMEO` / `SO_SNDTIMEO` pada server (`applyConnTimeout`, satu call per koneksi yang diterima). Pada client keduanya ditegakkan lewat `pollReady` (lihat [client.zig](#clientzig)), bukan `setsockopt`.

---

###### end of lld-uds
