# HLD: zix.Fix

FIX 4.x session protocol server. SOH-delimited (0x01) tag=value framing, built entirely in Zig: no C FFI, no external libraries. The engine answers the session messages itself (Logon, Logout, Heartbeat, TestRequest) and hands every application message to one optional `HandlerFn`, usually a comptime `Router`. Without a handler it echoes application messages back.

The FIX client is no longer part of `zix.Fix`. It moves to `zix.Client.Fix`, which is not ported yet.

---

## Status

Server implemented. Client not ported yet (`zix.Client.Fix`). See ADR-024 for the original design rationale.

---

## Goals

- Explicit over implicit: same config and dispatch model pattern as `zix.Tcp`.
- SOH-delimited framing: no length prefix, the message boundary is the checksum field (tag 10).
- Session layer built in: Logon, Logout, Heartbeat, and TestRequest are answered by the engine, so a caller only writes application handlers.
- No heap allocation per message: the session loop, the parser, the builder, and the handler arena use stack buffers.
- `.ASYNC` on every platform, `.EPOLL` and `.URING` on Linux. `run()` rejects a model the target cannot run with `ZixFix_Server_DispatchModelUnsupported`, before anything binds.
- `io: std.Io` is a config field, so `run()` takes no argument.

---

## Source Layout

```
src/zix/tcp/fix
|
|___/dispatch
|   |___UringWorker.zig      (one io_uring ring: accept, recv, session pass, send, heartbeat timer)
|   |___async.zig            (.ASYNC: one accept loop, one io task per session)
|   |___epoll.zig            (.EPOLL: shared-nothing epoll workers)
|   |___uring.zig            (.URING: bind, spawn, and join the ring workers)
|
|___Answer.zig               (one engine reply: bytes, close flag, log label)
|___BuildField.zig           (one outgoing field)
|___Config.zig               (server config, exported as ServerConfig)
|___ConnArgs.zig             (what one accepted connection needs)
|___Context.zig              (session identity, deadline helpers, handler arena)
|___Field.zig                (one parsed field)
|___Fix.zig                  (namespace: zix.Fix)
|___Request.zig              (zero-copy field view)
|___RespSink.zig             (coalescing reply buffer of the ring path)
|___Response.zig             (reply builder, sendMessage)
|___RingResult.zig           (one ring pass: consumed, close, served)
|___ServeOpts.zig            (per-connection serving knobs)
|___Server.zig               (Server: init, model gate, run)
|___Session.zig              (per-connection session state: sequence, peer CompID, heartbeat)
|___admin.zig                (Logon, Logout, Heartbeat, TestRequest, echo, idle answers)
|___builder.zig              (buildMessage)
|___checksum.zig             (computeChecksum, verifyChecksum)
|___clock.zig                (wallClockNs, monotonicMs)
|___connection.zig           (serve one accepted connection)
|___handler.zig              (HandlerFn, Reject on a handler error)
|___log.zig                  (lifecycle lines to the logger or std.log)
|___msg_type.zig             (MsgType constants)
|___parser.zig               (findMessageEnd, parseFields, getField)
|___ring.zig                 (processRing, heartbeatTick)
|___router.zig               (Route, Router)
|___serve.zig                (serveConn, the blocking session loop)
|___tag.zig                  (Tag enum)
|___wire.zig                 (SOH, VERSION, MAX_FIELDS, MAX_MSG_SIZE)
|___writer.zig               (fd write path, tl_resp_sink)
```

Export from `src/zix/lib.zig`:

```zig
pub const Fix = @import("tcp/fix/Fix.zig");
```

---

## Public API

| Symbol | Type | Description |
| :- | :- | :- |
| `zix.Fix.Server` | struct | `init(handler, config)`, then `run()` and `deinit()`. `handler: ?HandlerFn`, usually `Router(&routes).dispatch`. `null` keeps echo mode. Fields: `config`, `handler` |
| `zix.Fix.ServerConfig` | struct | See Server Config Fields below |
| `zix.Fix.DispatchModel` | enum(u8) | The shared model enum: `ASYNC=0`, `EPOLL=1`, `URING=2`, `IOCP=3`, `KQUEUE=4`. FIX runs `ASYNC`, `EPOLL`, and `URING` |
| `zix.Fix.ServeOpts` | struct | `logger`, `default_heartbeat_secs`, `heartbeat_timeout_ms`, `conn_timeout_ms`, `handler_timeout_ms`, `handler`: the knobs of `serveConn` |
| `zix.Fix.serveConn` | fn | `serveConn(stream, io, comp_id, opts) Error!void`: serves one session on an accepted stream, then closes it |
| `zix.Fix.HandlerFn` | type | `*const fn (req: *Request, res: *Response, ctx: *Context) anyerror!void` (the request trio) |
| `zix.Fix.Route` | struct | `msg_type: []const u8`, `handler: HandlerFn`, `timeout_ms: u32 = 0` |
| `zix.Fix.Router(routes)` | comptime fn | Returns a type with `route_slice` and `dispatch(req, res, ctx) anyerror!void`, matching `HandlerFn` |
| `zix.Fix.Request` | struct | `fields: []const Field`, `getField(tag) ?[]const u8`: zero-copy view over the received message |
| `zix.Fix.Response` | struct | `sendMessage(msg_type, extra) Error!void`: builds one message with the next MsgSeqNum and writes it to the peer |
| `zix.Fix.Context` | struct | `sender_comp_id`, `target_comp_id`, `deadline_ns`, `io`, `allocator` (4 KiB stack arena). Methods: `withTimeout`, `setTimeout`, `withDeadline`, `isExpired`, `timedOut` |
| `zix.Fix.Tag` | enum(u16) | Non-exhaustive enum of 55 standard FIX 4.x tag numbers. `@enumFromInt` covers a custom tag |
| `zix.Fix.MsgType` | namespace | 44 compile-time string constants for MsgType (tag 35). See MsgType Constants |
| `zix.Fix.Field` | struct | `tag: Tag`, `value: []const u8`: zero-copy slice into the receive buffer |
| `zix.Fix.BuildField` | struct | `tag: Tag`, `value: []const u8`: input to `buildMessage` |
| `zix.Fix.SOH` | u8 | `0x01`: field delimiter |
| `zix.Fix.VERSION` | []const u8 | `"FIX.4.2"` |
| `zix.Fix.MAX_FIELDS` | usize | 64: max fields parsed per message |
| `zix.Fix.MAX_MSG_SIZE` | usize | 8192: max message bytes |
| `zix.Fix.findMessageEnd` | fn | Index one past the SOH that ends the first complete message, or null |
| `zix.Fix.parseFields` | fn | `parseFields(buf, out) Error!usize`: fills `out` with zero-copy fields |
| `zix.Fix.getField` | fn | Value of the first field with the given `Tag`, or null |
| `zix.Fix.computeChecksum` | fn | Sum of the bytes mod 256 |
| `zix.Fix.verifyChecksum` | fn | True when tag 10 matches the bytes before it |
| `zix.Fix.buildMessage` | fn | `buildMessage(out, sender, target, seq, msg_type, extra) Error!usize`: builds a complete message into `out` |
| `zix.Fix.wallClockNs` | fn | Wall clock in nanoseconds since the Unix epoch, the base of `deadline_ns` (`RtlGetSystemTimePrecise` on Windows) |

Removed from the old surface:

| Old symbol | Now |
| :- | :- |
| `zix.Fix.Client`, `zix.Fix.ClientConfig` | `zix.Client.Fix`, `zix.Client.Fix.Config` (not ported yet) |

---

## Server Config Fields

| Field | Default | Description |
| :- | :- | :- |
| `io` | required | Io backend. Caller-provided, must outlive the server |
| `ip` | required | Bind address |
| `port` | required | Bind port. Must be non-zero, `init` rejects 0 |
| `comp_id` | required | Server SenderCompID (tag 49) |
| `dispatch_model` | required | `.ASYNC`, `.EPOLL`, or `.URING`. `.EPOLL` and `.URING` are Linux only, `.IOCP` and `.KQUEUE` are rejected |
| `kernel_backlog` | 1024 | TCP listen backlog |
| `workers` | 0 | `.EPOLL` and `.URING` worker count, 0 = the CPUs this process may run on. Ignored by `.ASYNC` |
| `worker_stack_size_bytes` | 512 KiB | Stack of each `.EPOLL` and `.URING` worker thread. Under `.URING` the handlers run on it |
| `reuseport_cbpf` | false | `SO_ATTACH_REUSEPORT_CBPF` steering under `.EPOLL` and `.URING`: a new connection goes to the worker pinned to the receiving CPU. A kernel that refuses it keeps the default hash and a WARN line is logged |
| `uring_send_buf_size` | 64 KiB | Per-connection send buffer under `.URING`. A larger reply skips the buffer and is written directly |
| `uring_max_conns_per_worker` | 65536 | Max connections one `.URING` worker tracks (fd-indexed slot table). A connection past the cap is closed |
| `default_heartbeat_secs` | 30 | HeartBtInt (tag 108) sent in the Logon reply when the peer omits it |
| `heartbeat_timeout_ms` | 0 | 0 = off. After this much silence a logged-on session gets a TestRequest (35=1). Another silent interval sends Logout (35=5) and closes. Before Logon, silence closes without a message under `.ASYNC` and `.EPOLL` |
| `conn_timeout_ms` | 0 | 0 = off. Used only when `heartbeat_timeout_ms` is 0: silence for this long closes the connection, no TestRequest. `.URING` does not apply it |
| `handler_timeout_ms` | 0 | 0 = no cap. Sets `Context.deadline_ns` before the handler runs. `Route.timeout_ms` can only tighten it |
| `logger` | null | Optional logger for lifecycle lines and one `session()` line per message |

---

## Protocol Overview

FIX (Financial Information eXchange) 4.x uses SOH (0x01) as the field delimiter. Each field is `tag=value\x01`. A message starts at tag 8 (BeginString) and ends with tag 10 (CheckSum) plus a final SOH. A Logon from `CLIENT` to `ZIX`:

```
8=FIX.4.2\x019=48\x0135=A\x0149=CLIENT\x0156=ZIX\x0134=1\x0152=20260520-00:00:00\x0110=196\x01
```

Key standard tags:

| Tag | Name | Role |
| :- | :- | :- |
| 8 | BeginString | Always `FIX.4.2` in this implementation |
| 9 | BodyLength | Byte count from tag 35 through the SOH before tag 10 |
| 35 | MsgType | `A` Logon, `5` Logout, `0` Heartbeat, `1` TestRequest, `D` NewOrderSingle, and so on |
| 49 | SenderCompID | Sending party identity |
| 56 | TargetCompID | Receiving party identity |
| 34 | MsgSeqNum | Per-session sequence number, starts at 1 |
| 52 | SendingTime | Fixed `20260520-00:00:00` in built messages, the same bytes as the old tree |
| 10 | CheckSum | Sum of the message bytes before tag 10, mod 256, three decimal digits |

---

## Tag Enum

FIX tag numbers travel as ASCII integers (`35`, `49`, `108`). Reading numeric literals needs the FIX spec in memory, so `zix.Fix.Tag` is a non-exhaustive `enum(u16)` that names the standard numbers. The wire format does not change.

```zig
pub const Tag = enum(u16) {
    MsgType = 35,
    SenderCompID = 49,
    TargetCompID = 56,
    MsgSeqNum = 34,
    HeartBtInt = 108,
    // ... 55 tags total
    _, // any u16 is a valid Tag value
};
```

The members are PascalCase on purpose: they are the FIX field names verbatim.

### Covered tags

Session layer: `BeginString` (8), `BodyLength` (9), `CheckSum` (10), `MsgSeqNum` (34), `MsgType` (35), `SenderCompID` (49), `SenderSubID` (50), `SendingTime` (52), `TargetCompID` (56), `TargetSubID` (57), `PossDupFlag` (43), `PossResend` (97), `EncryptMethod` (98), `HeartBtInt` (108), `TestReqID` (112), `OrigSendingTime` (122), `GapFillFlag` (123), `LastMsgSeqNumProcessed` (369).

Order and execution: `Account` (1), `AvgPx` (6), `ClOrdID` (11), `CumQty` (14), `Currency` (15), `ExecID` (17), `ExecTransType` (20), `HandlInst` (21), `LastPx` (31), `LastShares` (32), `OrderID` (37), `OrderQty` (38), `OrdStatus` (39), `OrdType` (40), `OrigClOrdID` (41), `Price` (44), `RefSeqNum` (45), `Side` (54), `StopPx` (99), `TimeInForce` (59), `TransactTime` (60), `ExecType` (150), `LeavesQty` (151).

Instrument: `SecurityID` (48), `SecurityIDSource` (22), `Symbol` (55), `Text` (58), `ExDestination` (100), `SecurityType` (167), `MaturityMonthYear` (200), `SecurityExchange` (207), `TradeDate` (75).

Repeating group counts: `NoRelatedSym` (146), `NoMDEntries` (268), `NoPartyIDs` (453), `NoUnderlyings` (539), `NoLegs` (555).

### How to use

Reading a field by name:

```zig
const msgtype = zix.Fix.getField(fields, .MsgType) orelse return;
const sender = zix.Fix.getField(fields, .SenderCompID) orelse "";
const seq_text = zix.Fix.getField(fields, .MsgSeqNum) orelse "0";
```

Building a message with named fields:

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

### Custom and extension tags

Any `u16` is a valid `Tag`. `@enumFromInt` names a tag that is not listed:

```zig
const custom: zix.Fix.Tag = @enumFromInt(9001);
const extra = [_]zix.Fix.BuildField{
    .{
        .tag = custom,
        .value = "custom-data",
    },
};
```

`parseFields` turns every wire integer into a `Tag`, so a received custom tag needs no conversion.

### Considerations

- The backing type is `u16`, the same as `Field.tag` and `BuildField.tag`. No runtime cost over a raw `u16`.
- An unknown tag from the wire compares with `==` and prints as its integer.
- The enum does not validate tag values or FIX version rules. Semantic checks stay with the application.
- `getField` takes a `Tag`, so a raw integer literal does not compile. Use the name or `@enumFromInt(n)`.

---

## Session Layer

The engine answers the session messages itself. Every outgoing message takes the next MsgSeqNum of the session, starting at 1.

| MsgType (tag 35) | Server action |
| :- | :- |
| `A` (Logon) | Store the peer SenderCompID, reply Logon with the CompIDs swapped, `EncryptMethod` 0, and the peer HeartBtInt (or `default_heartbeat_secs`) |
| `5` (Logout) | Reply Logout, then close |
| `0` (Heartbeat) | Reply Heartbeat, keeping the TestReqID when the peer sent one |
| `1` (TestRequest) | Reply Heartbeat with the TestReqID |
| any other, handler set, after Logon | Run the handler. A message the handler does not answer gets nothing |
| any other, handler set, before Logon | Echo, the same as without a handler |
| any other, no handler | Echo the body back with a fresh session header |

The session closes without a reply on a bad checksum, a message without MsgType, a malformed field (non-numeric tag, or more than `MAX_FIELDS` fields), and a Logon SenderCompID longer than 64 bytes.

### Heartbeat and idle timeout

| Setting | Behavior |
| :- | :- |
| `heartbeat_timeout_ms` > 0, logged on | silence for one interval sends TestRequest, silence for the next interval sends Logout and closes |
| `heartbeat_timeout_ms` > 0, before Logon | silence for one interval closes without a message (`.ASYNC` and `.EPOLL`) |
| `heartbeat_timeout_ms` = 0, `conn_timeout_ms` > 0 | silence for `conn_timeout_ms` closes without a message (`.ASYNC` and `.EPOLL`) |
| both 0 | no timer, the session waits for the peer |

Under `.URING` one timer per worker checks every logged-on session each `heartbeat_timeout_ms`, so a session can stay silent up to two intervals before the TestRequest. A session that never logs on is not timed out on the ring.

---

## MsgType Constants

FIX MsgType values (tag 35) are ASCII strings, not integers. `zix.Fix.MsgType` holds 44 compile-time string constants covering FIX 4.0 to 4.4. Use them instead of raw string literals.

```zig
// Session
zix.Fix.MsgType.Heartbeat                   // "0"
zix.Fix.MsgType.TestRequest                 // "1"
zix.Fix.MsgType.ResendRequest               // "2"
zix.Fix.MsgType.Reject                      // "3"
zix.Fix.MsgType.SequenceReset               // "4"
zix.Fix.MsgType.Logout                      // "5"
zix.Fix.MsgType.Logon                       // "A"

// Application (single-char)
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
// ... and more (Quote, MarketData*, Security*, TradingSession*, and so on)

// Application (two-char, FIX 4.3 and 4.4)
zix.Fix.MsgType.TradeCaptureReport          // "AE"
zix.Fix.MsgType.OrderMassStatusRequest      // "AF"
```

---

## Router and Application Message Dispatch

Routes are wrapped in `zix.Fix.Router(&routes)` and `.dispatch` is passed to `zix.Fix.Server.init`. Session messages never reach the router.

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

`Server.init` takes `handler: ?HandlerFn`. `null` keeps echo mode.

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

| Type | Members |
| :- | :- |
| `Request` | `fields: []const Field`, `getField(tag) ?[]const u8` (zero-copy view over the received fields) |
| `Response` | `sendMessage(msg_type, extra)`: builds with the swapped CompIDs and the next MsgSeqNum, then writes. Independent of `Context` |
| `Context` | `sender_comp_id`, `target_comp_id` (session identity), `deadline_ns: ?u64` (absolute wall-clock deadline in nanoseconds, null = none), `io`, `allocator` (4 KiB `FixedBufferAllocator` on the stack, no heap call), and `withTimeout`, `setTimeout`, `withDeadline`, `isExpired()`, `timedOut()` |

### Deadline Override

```zig
ctx.deadline_ns = zix.Fix.wallClockNs() + 2 * std.time.ns_per_s; // extend to 2 s
ctx.deadline_ns = null; // disable
// or with the helpers: ctx.setTimeout(2_000) and ctx.withDeadline(deadline_ns)
```

The deadline is cooperative: the engine sets it, the handler checks `isExpired()`.

### Router (comptime)

`Router(routes)` builds a `dispatch` that matches `HandlerFn`. The route table is a comptime argument and the match loop is unrolled with `inline for`.

`dispatch` reads MsgType with `req.getField(.MsgType)`, picks the first matching route, tightens `ctx.deadline_ns` with `Route.timeout_ms` when it is set (a tighter server deadline is kept), then calls the route handler. A message without MsgType or without a matching route is ignored. Pass `Routes.dispatch` to `Server.init`, or call it directly when driving `serveConn` by hand.

---

## Handler Error Policy

The handler returns `anyerror!void`, and `res.sendMessage` returns an error union, so both the build and the write are reportable.

| Condition | What the engine sends |
| :- | :- |
| the handler returned an error having sent nothing | Reject (35=3) with `RefSeqNum` (tag 45) of the failed message and `Text` (tag 58) `handler error` |
| the handler returned an error after sending a message | nothing, the message it sent stands as the answer |
| the handler caught the error itself | nothing, the handler owns the answer |

`res.sendMessage` reports:

- `ZixFix_Response_MessageTooLarge` when the built message does not fit `MAX_MSG_SIZE`.
- `ZixFix_Response_BrokenPipe` when the peer is gone.

`try` is how the Reject above is reached. A handler that wants another answer catches instead:

```zig
fn handleNewOrder(
    req: *zix.Fix.Request,
    res: *zix.Fix.Response,
    ctx: *zix.Fix.Context,
) anyerror!void {
    _ = ctx;

    // try: a failure here is answered with a Reject carrying the RefSeqNum
    const filled = try matchOrder(req);

    // catch: the answer is the handler's, the engine adds nothing
    res.sendMessage(zix.Fix.MsgType.ExecutionReport, filled.fields) catch {
        try res.sendMessage(zix.Fix.MsgType.OrderCancelReject, filled.reject_fields);
    };
}
```

A Reject is never sent on top of a message the handler already sent: to a counterparty that reads as two contradicting answers to one message.

---

## Framing

FIX uses delimiter framing (SOH = 0x01), not a length prefix. `serveConn` reads into one 16 KiB buffer (`MAX_MSG_SIZE * 2`) with one buffered fill per read and runs `findMessageEnd` over the buffered bytes. Each whole message is answered, then dropped from the front of the buffer, so pipelined messages and a partial next message are kept. `TCP_NODELAY` is set on every session, so the replies of a pipelined batch are not held until the client acknowledges the first.

```
read buffer:  [complete message][next messages or a partial one][free]
               answered, then tossed
```

A buffer that fills without a message end ends the session with `ZixFix_Serve_MessageTooLarge`. The `.URING` worker uses a 64 KiB receive buffer per connection and closes the connection in the same case.

---

## Dispatch Models

| Model | Workers | Platform |
| :- | :- | :- |
| `.ASYNC` | one accept loop, one io task per session | every platform |
| `.EPOLL` | shared-nothing epoll workers, one io task per session | Linux |
| `.URING` | shared-nothing io_uring workers, the session runs on the ring | Linux |
| `.IOCP`, `.KQUEUE` | rejected | not supported by `zix.Fix` |

### ASYNC

One accept loop hands each connection to a concurrent io task that runs `serveConn`. `workers` is ignored.

```mermaid
flowchart TD
    A["server.run()"] --> B["resolve and listen on ip:port"]
    B --> C["accept loop"]
    C --> D["stream = accept(io)"]
    D --> E["group.concurrent(dispatchConn)"]
    E --> C
    E --> F["serveConn(stream, io, comp_id, opts)"]
    F --> G["stream closed"]
```

- When the io has no concurrency left, the session runs inline on the accept loop.
- An accept failure is logged and the loop keeps accepting. When descriptors or memory run out, the next accept waits 10 ms. A canceled or shut down listener ends `run()`, and the open sessions are canceled with it.

### EPOLL

Shared-nothing: each worker owns one `SO_REUSEPORT` listener and one epoll instance, and is pinned to its CPU slot (physical cores first).

- All listeners bind in `run()` before any worker starts, so a bind failure returns from `run()` as `ZixFix_Server_ListenFailed`.
- A worker only accepts. Each accepted connection runs `serveConn` as an io task.
- `reuseport_cbpf` attaches CPU steering to the listener group.
- When descriptors or memory run out, the worker leaves its listener alone for 10 ms and the open sessions go on. Waiting clients stay in the kernel backlog. A WARN line is logged at most once per second per listener. `.URING` does the same.
- A worker that cannot set up its epoll loop stops the whole group, and `run()` returns `ZixFix_Server_SetupFailed`.

### URING

One ring and one `SO_REUSEPORT` listener per worker, pinned like `.EPOLL`. The session runs on the ring: the worker receives into the connection buffer, answers every whole message, and sends the replies of one batch together.

```mermaid
flowchart TD
    A["multishot accept"] --> B["recv into the connection buffer"]
    B --> C["processRing: answer every whole message"]
    C --> D["replies staged in RespSink"]
    D --> E{"replies staged?"}
    E -- yes --> F["one send for the batch"]
    E -- no --> B
    F --> B
    T["heartbeat timer"] --> H["heartbeatTick per session"]
    H --> I["TestRequest, then Logout and shutdown"]
```

- One connection is half-duplex: while a send is in flight no recv is armed.
- The handler runs on the worker thread, so a slow handler delays every session of that worker.
- There is no fallback. When a ring cannot be created (seccomp, `RLIMIT_MEMLOCK`, an old kernel), `run()` returns `ZixFix_Server_SetupFailed`.
- `conn_timeout_ms` is not applied on the ring.

---

## Server Lifecycle

```mermaid
flowchart TD
    A["Server.init(handler, config)"] --> B{"port == 0?"}
    B -- yes --> X["ZixFix_Server_PortNotConfigured"]
    B -- no --> C["server.run()"]
    C --> D{"model runs on this target?"}
    D -- no --> Y["ZixFix_Server_DispatchModelUnsupported"]
    D -- yes --> E["ignore SIGPIPE"]
    E --> F["dispatch model: bind, accept, serve"]
    F --> G["run() returns, resources released"]
```

- `init` only checks the config. No socket is opened.
- `run()` binds, starts the accept loop or the workers, and blocks.
- `deinit()` is a no-op. `run()` releases its listeners and workers when it returns.

---

## Error Handling

`zix.Fix.Server.Error`:

| Error | Source | Meaning |
| :- | :- | :- |
| `ZixFix_Server_PortNotConfigured` | `init` | `config.port` is 0 |
| `ZixFix_Server_DispatchModelUnsupported` | `run()` | `config.dispatch_model` cannot run on this target |
| `ZixFix_Server_Unsupported` | `run()` | the epoll or uring model is not available on this target |
| `ZixFix_Server_ResolveFailed` | `run()` | `config.ip` is not an IP address |
| `ZixFix_Server_ListenFailed` | `run()` | bind or listen failed |
| `ZixFix_Server_OutOfMemory` | `run()` | no memory for the worker tables (`.EPOLL`, `.URING`) |
| `ZixFix_Server_SpawnFailed` | `run()` | a worker thread could not start |
| `ZixFix_Server_SetupFailed` | `run()` | a worker could not set up its epoll loop or io_uring ring |

Other public error sets:

| Function | Errors |
| :- | :- |
| `parseFields` | `ZixFix_Parser_BadTag` (a tag that is not a u16), `ZixFix_Parser_TooManyFields` (more fields than `out`) |
| `buildMessage` | `ZixFix_Builder_MessageTooLarge` (the message does not fit `out` or `MAX_MSG_SIZE`) |
| `Response.sendMessage` | `ZixFix_Response_MessageTooLarge`, `ZixFix_Response_BrokenPipe` |
| `serveConn` | `ZixFix_Serve_MessageTooLarge`, `ZixFix_Serve_WriteFailed`, `ZixFix_Serve_CompIdTooLong` |

---

## Examples

| File | Dispatch model | Port | Audience |
| :- | :- | :- | :- |
| `examples/fix_server.zig` | picked per target (`.URING` on Linux, `.ASYNC` elsewhere) | 9048 | echo mode, one server for every platform |
| `examples/fix_server_trading.zig` | `.ASYNC` | 9053 | router for NewOrderSingle and OrderCancelRequest, a JSON line per order in `orders.jsonl`, logger, timeouts |

Build both with `zig build zix-example-fix`. The client examples (`fix_client`, `fix_client_raw`, `fix_client_trading`) land with `zix.Client.Fix`.

---

## Logger Integration

`ServerConfig.logger: ?*Logger = null`. When set:

- `system(level, "fix", ...)` for the listening line, setup failures, accept errors, a refused `reuseport_cbpf`, and the per-worker count when a worker stops (connections accepted under `.EPOLL`, messages served under `.URING`).
- `session(msg_type, sender, target, seq, state)` after each message. `state` is `Logon`, `Logout`, `Heartbeat`, `TestRequest`, `msg` (echo), or `dispatch` (handler).

Without a logger, the lifecycle lines go to `std.log` and the `session()` lines are skipped.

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

See `docs/hld-logger-en.md` for the log line format and config details.

---

## Platform Support

- `.ASYNC` runs wherever `std.Io.net.IpAddress` is available.
- `.EPOLL` and `.URING` are Linux only.
- On Windows the heartbeat and idle timeouts degrade to a blocking read: the readiness wait needs the Windows I/O shim, deferred together with the IOCP and kqueue work. A session there is still served.

---

###### end of hld-fix
