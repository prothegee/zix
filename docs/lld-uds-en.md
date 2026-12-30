# LLD: zix.Uds

Internal implementation details. For design rationale see [`docs/hld-uds.md`](hld-uds.md) and ADR-010.

---

## Server.zig, serve.zig, handler.zig

### Server record

```zig
// Server.zig, exported as zix.Uds.Server
config: Config,
handler: *const HandlerFn,

pub fn init(comptime handler: HandlerFn, config: Config) Error!Self   // PathEmpty, Unsupported
pub fn deinit(self: *Self) void                                       // no-op, run() releases everything
pub fn run(self: *const Self) Error!void                              // MaxRecvBufZero, PathInvalid, ListenFailed
```

The built-in echo default is the public `zix.Uds.echoHandler`, passed explicitly to `init`.

### run()

`Server.run()` checks `max_recv_buf`, ignores SIGPIPE, then calls `serve.run`:

```
1. unlink config.path (ignore error, stale socket cleanup)
2. UnixAddress.init(config.path)                         <- PathInvalid
3. address.listen(io, .{ .kernel_backlog })              <- ListenFailed
4. defer: server.deinit(io) + unlink config.path
5. connections: std.Io.Group, connections.cancel(io) when run() returns
6. accept loop:
       stream = server.accept(io)
           Canceled, SocketNotListening -> return
           any other error              -> log WARN, accept again (after 10 ms when
                                           out of descriptors or memory)
       applyConnTimeout(stream.socket.handle, config.recv_timeout_ms, config.send_timeout_ms)
       connections.concurrent(io, dispatchConn, args), or inline when no concurrency is left
```

One thread accepts. `applyConnTimeout` sets `SO_RCVTIMEO` / `SO_SNDTIMEO` per connection (a no-op when both are 0). `dispatchConn` logs "connection accepted" when a logger is set, then calls the handler. A group task frees its resources when it returns.

### echoHandler()

```
defer stream.close(io)
loop:
    read 4-byte header (loop until 4 bytes received)
    len = readInt(u32, &hdr, .big)
    if len > payload_buf.len (4096): return  // oversized, close
    read len payload bytes
    write hdr + payload back (echo)
    flush
```

Stack buffers only (no heap allocation inside `echoHandler`).

---

## client.zig

This section describes the 0.5.x client. It moves to `zix.Client.Uds` and is not in 0.6.x yet.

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
if config.send_timeout_ms > 0:
    poll(fd, POLLOUT, config.send_timeout_ms) -> error.ZixSendTimeout on 0 ready   // SO_SNDTIMEO is not used: std.Io.Threaded panics on EAGAIN
write [u32 len, BE][payload]
flush
```

Stack write buffer (4096 bytes). Blocks until the frame is sent.

### recvMsg()

```
if config.recv_timeout_ms > 0:
    poll(fd, POLLIN, config.recv_timeout_ms) -> error.ZixRecvTimeout on 0 ready   // SO_RCVTIMEO is not used: std.Io.Threaded panics on EAGAIN
read 4-byte header (loop until 4 bytes)
len = readInt(u32, &hdr, .big)
if len > buf.len: return error.ZixMessageTooLarge
read len payload bytes into buf[0..len]
return buf[0..len]
```

Stack read buffer (4096 bytes). Returns a slice into the caller's `buf`.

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

`allocator` is present in `ServerConfig` for API consistency with `zix.Udp.ServerConfig` and to allow future extensions (e.g. connection pool, per-connection allocations). The current implementation does not heap-allocate: all buffers are stack-local inside the handler.

`recv_timeout_ms` / `send_timeout_ms` set `SO_RCVTIMEO` / `SO_SNDTIMEO` on the server (`applyConnTimeout`, one call per accepted connection). On the client both are enforced via `pollReady` instead (see [client.zig](#clientzig)), not `setsockopt`.

---

###### end of lld-uds
