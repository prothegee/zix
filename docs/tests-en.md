# Tests: zix

---

## Running Tests

```sh
# unit tests only (silent on success)
zig build unit-test

# integration tests: components wired together, no live server
zig build integration-test

# behaviour tests: observable API contracts
zig build behaviour-test

# edge tests: boundary conditions and error paths
zig build edge-test

# all of the above at once
zig build test-all
```

`zig build` alone does **not** run tests: test steps are separate named steps not wired into the default install step.

Platform behavior: with a foreign `-Dtarget` every suite compiles for that target and execution is skipped with a warning. On a non-Linux host, tests that exercise the Linux-only EPOLL / URING paths print a warn and skip, and tests scaffolded on Linux-only syscalls skip silently. The `test-runner-*` steps behave the same way: a foreign target compiles the runner plus its servers and passes, and on a non-Linux host every EPOLL / URING scenario reports a PASS line with a warn instead of running.

---

## Unit Tests

Source: `src/lib.zig`. Each module is exercised via `std.testing.refAllDecls`, which verifies every public declaration compiles and any inline `test` blocks pass.

### zix.Tcp (raw)

Since 0.6.x these tests live in each source file under `src/zix/tcp/` and run through `src/zix/test.zig` (`zig build zix-unit_edge-test`). They also cover what the old integration, behaviour, and edge TCP files did. The client tests land with `zix.Client.Tcp`.

| Module | Coverage |
| :- | :- |
| `tcp/Config.zig` | every default (kernel_backlog 4096, workers 0, worker_stack_size_bytes 512 KiB, reuseport_cbpf false, max_recv_buf 4096, uring_send_buf_size 64 KiB, uring_max_conns_per_worker 65536, timeouts 0, logger null), explicit overrides, a zero port kept by the record, the u31 and u32 maxima |
| `tcp/args.zig` | parsePort (valid, past the u16 max, malformed, empty), `--ip` and `--port` overrides, a bad or missing value keeps the config, unknown flags skipped, the last repeated flag wins, the program name skipped, empty args |
| `tcp/frame.zig` | `FRAME_LEN_PREFIX` and `FRAME_MAX_PAYLOAD`, readFrame (one frame, frames in order, zero length is Empty, past the buffer is TooLarge, equal to the buffer, truncated prefix and payload are Closed), writeFrame (prefix and payload, empty payload, no room is WriteFailed, past the u32 max is TooLarge), writeAllDirectFD (all bytes, empty no-op, bad fd is BrokenPipe), frameRespond (prefix and payload, bad fd, past the u32 max), writeAllFD with and without a sink, a failed sink is BrokenPipe, writeAllFD to another fd skips the sink |
| `tcp/RespSink.zig` | starts empty, append stages, an exact fill does not flush, a flush before overflow, an oversize append flushes then writes direct, a coalesced flush, an empty flush is a no-op, failed on a bad fd, a zero-length buf writes direct |
| `tcp/handler.zig` | echoHandler matches HandlerFn, buffer sizes, echoes one frame, frames in order, a payload at the 4096 cap, closes past the cap, closes on an empty frame, returns when the peer closes first, returns on a truncated prefix |
| `tcp/log.zig` | logSystem writes to the attached logger, falls back to std.log, logWith writes to the given logger and falls back to std.log |
| `tcp/ConnArgs.zig` | callbacks and logger default to null, keeps the handler, keeps the frame callback, keeps the stream handle |
| `tcp/connection.zig` | msToTimeval split and edges, elapsedMs small and 0 for a future start, applyConnTimeout no-op, SO_RCVTIMEO, SO_SNDTIMEO, recv only (Linux), getPeerAddr on a bad fd and on loopback, dispatchConn runs the handler, routes frames to frame_fn, prefers frame_fn when both are set, the frame loop closes on an empty frame, no callback closes the stream, the closed connection is logged, setNoDelay sets the option and ignores a bad fd, frameBuffered for a whole / partial / u32 max frame, a batch answered in order, a reply sent before waiting for the rest of a frame, a reply larger than the staging buffer |
| `tcp/dispatch/async.zig` | connArgs copies the callbacks and logger, run is ResolveFailed and ListenFailed, a frame echoed through the handler, frames served through frame_fn (loopback, then cancel), which accept errors mean out of resources |
| `tcp/dispatch/epoll.zig` (Linux) | workerCount, setNonBlock on a bad fd, failSetup, run is ResolveFailed and ListenFailed, workerMain echoes through the handler, serves frames through frame_fn, serves connections one after another, returns once stop is set, `acceptAll` reports `MFILE` when out of descriptors |
| `tcp/dispatch/UringWorker.zig` (Linux) | user_data round trip (every field, a negative fd, the u24 max gen), frameFits edges, dispatch (a whole frame, coalesced replies, a partial frame kept, a partial prefix waits, zero length closes, past buf closes, frames before a bad one are served, the sink is cleared, a failed oversize reply closes), init and deinit, service over a loopback listener (skipped without io_uring), an accept out of descriptors arms a timeout, a lost client re-arms at once |
| `tcp/dispatch/uring.zig` (Linux) | workerCount, failSetup, run is ResolveFailed and ListenFailed, workerMain serves a frame and stops (skipped without io_uring) |
| `tcp/Server.zig` | PortNotConfigured on init and initFramed, config stored, init sets the handler only, initFramed sets the frame callback only, initArgs port override and an override to 0, initFramedArgs ip override, deinit is safe, gateDispatchModel (ASYNC, EPOLL and URING on Linux, IOCP and KQUEUE rejected), run with KQUEUE is DispatchModelUnsupported, ResolveFailed on every model and shape, ListenFailed, ASYNC echo and framed roundtrips, the error translation tables |
| `tcp/Tcp.zig` | the exported names, ServerConfig and DispatchModel identity, HandlerFn and FrameFn shapes, echoHandler and frameRespond identity, no Http re-export, a zero port rejected through the namespace |

### zix.Http1

| Module | Coverage |
| :- | :- |
| `tcp/http1/method.zig` | `refAllDecls` + round-trip over every code including `QUERY` (RFC 10008), QUERY resolving from its wire token and never reported as GET, case-sensitive matching, `codeFromString` reporting an unknown token as null, a token past `MAX_TOKEN_LEN` refused by the length switch, `enumFromString` keeping its GET fallback |
| `tcp/http1/content.zig` | `refAllDecls` + round-trip: `typeFromString` / `stringFromEnum` for every enum variant, the RFC 10008 query types resolving from their strings, the 33-byte longest media type fitting the lowercase buffer, a value past `MAX_TYPE_LEN` reporting no match instead of panicking, `typeFromHeader` dropping parameters and staying case-insensitive |
| `tcp/http1/core.zig` | `refAllDecls` + behavioral: parseHead (GET fields, query split from path, POST Content-Length, HTTP/1.0 keep_alive default + Connection override, Expect 100-continue), getHeader case-insensitive, queryParam, parseRange, percentDecode, buildSimpleHeaderInto, sendSimpleFD into the active RespSink with no buffer bounce, cache no-op / store-then-hit / key separation by path and query, chunkedFrame walk (asks for more mid-body, terminator length, malformed vs too-large vs unfinished, data that spells the terminator, pipelined stop), decodeChunkedInBuf (in-place decode, source untouched while unfinished), ASYNC serveConn body path (fitting and over-large delivery with bodyReceived / bodyComplete reporting, the start of the body rather than drain leftovers, drain keeps the pipelined request, 413 declared and chunked past the buffer, 400 malformed chunked, 100 Continue, chunked arriving after the head, pipelined request behind a chunked body) |
| `tcp/http1/request.zig` | `refAllDecls` + behavioral: body returns the engine-delivered slice, bodyReceived defaults to the slice length and takes the engine override, bodyComplete defaults true and takes the engine override, fromRaw parses a raw buffer with body |
| `tcp/http1/server.zig` | `refAllDecls` + behavioral: config validation (ASYNC / EPOLL / URING), serveEpollConn answers a pipelined burst in order, EPOLL cache miss-then-hit + effectiveCacheEntries memory ceiling, ConnTable slab lifecycle + ws_recv_buf sizing, serveEpollWs drains to EAGAIN, parseGetFastPath (GET / query / rejects POST and HTTP/1.0 / raw headers), initUringRing yields a usable ring, URING finishClose rings the close (`prep_close`) and recycles the slot |
| `tcp/http1/dispatch/epoll.zig` (Linux) | behavioral body path: drain-then-serve reports the counted total, exact drain leaves the pipelined request intact, a peer that quits mid-drain is never served, a fitting body waits for the full count, 413 for a declared body past the limit and a chunked body past the body buffer, 400 on malformed chunked, one 100 Continue while the body is still arriving, `acceptAll` with nothing pending / out of descriptors reports `MFILE`, the two listener data words differ |
| `tcp/http1/dispatch/uring.zig` (Linux) | behavioral body path: a fully-present chunked body decodes, an oversized body is deferred and served with the counted total, a deferred request stays parked while its drain is unfinished, a fitting body waits for the full count, 413 declared and chunked, 400 malformed chunked, 100 Continue while the body is still arriving, an accept out of descriptors arms a timeout (cleartext and TLS), a lost client re-arms at once, the end of the pause arms the accept |
| `multiplexers/AcceptPause.zig` | which errno values mean out of resources, one log line per second, no pause keeps the timeout, a paused listener reports nothing, a short wait while paused, watched again after the pause, retry when the watch fails |
| `multiplexers/ConnPark.zig` | an empty park and an idle socket report nothing, the token of a readable socket, one-shot until rearm, a hangup is readable, a closed socket leaves, WatchFailed on a bad descriptor |
| `tcp/http1/ConnRegistry.zig` | register, deregister (first, middle, twice, unknown), pop, shutdownAll, Closed after shutdownAll, evict by deadline |
| `tcp/http1/serve.zig` | one request, `431`, WebSocket loop and `1009`, serveReady parks an idle connection, answers a pipelined burst first, closes on `Connection: close` and on a hangup |
| `tcp/http1/dispatch/async.zig` | connArgs, workerCount, acceptAction, lingers, loopback: idle connections do not hold a new one, a parked connection is served again, 40 connections on 3 workers, an io with little or no concurrency, a clean cancel with idle and half-sent requests, no leak |
| `tcp/http1/websocket.zig` | `refAllDecls` + behavioral: acceptKey RFC 6455 vector, buildFrame/parseFrame round-trip, SIMD unmask matches scalar (and tail bytes), buildHeader prefix, pump echoes over a socketpair, pumpRing stages then reports close, broadcast fan-out (+ dead-fd skip, empty list) |
| `tcp/http1/router.zig` | `refAllDecls` + behavioral: matchParam, comptime router |
| `tcp/http1/config.zig` | `refAllDecls` (default values exercised by `tests/behaviour/http1/config_test.zig`) |

### zix.Udp

Since 0.6.x these tests live in each source file under `src/zix/udp/` and run through `src/zix/test.zig` (`zig build zix-unit_edge-test`). They also cover what the old integration, behaviour, and edge UDP files did. The client tests land with `zix.Client.Udp`.

| Module | Coverage |
| :- | :- |
| `udp/Udp.zig` | every re-export (Server, Raw, ServerConfig, DispatchModel, Endianness, FeedbackResult, toEndian, HandlerFn, Sink), has no Client, a zero port rejected through the namespace |
| `udp/Config.zig` | every default, explicit overrides, a zero port kept by the record, a negative `poll_timeout_ms`, the u32 max `conn_timeout_ms` |
| `udp/args.zig` | parsePort (valid, past the u16 max, malformed, negative, empty), `--ip` and `--port` overrides, a bad or missing value keeps the config, unknown flags ignored, the last repeated port wins, a port override of 0 |
| `udp/log.zig` | logSystem writes to the attached logger, respects the console level, falls back to std.log, warnPacket without a logger is dropped |
| `udp/endianness.zig` | backing values NATIVE 0, LITTLE 1, BIG 2, exactly three members |
| `udp/packet.zig` | NATIVE and the host order are no-ops, u8 arrays and bool fields left alone, integer, float, and array fields swapped, LITTLE and BIG round-trip |
| `udp/feedback.zig` | ACK 0x06, NACK 0x15, the three FeedbackResult tags |
| `udp/ClientRecord.zig` | keeps the peer address and index, a different port is a different peer, an IPv6 peer |
| `udp/server.zig` | PortNotConfigured, config kept, port override, pollInterval edges, fmtAddr, trackClient, checkDisconnections, snapshotPeers, run is ResolveFailed and BindFailed, loopback: echo, ACK, NACK, a silent drop, a broadcast relay |
| `udp/handler.zig` | a HandlerFn replies through the sink or replies nothing |
| `udp/Sink.zig` | reply and replyTo queue, the bytes are copied, a full batch flushes first, a reply past the buffer or a failed flush is dropped |
| `udp/serve.zig` | serveDatagram hands over the bytes and the peer, replies to the sender, passes an empty datagram |
| `udp/raw.zig` | PortNotConfigured, config kept, port override, IOCP, KQUEUE, and EPOLL off Linux are DispatchModelUnsupported, ParseFailed, BindFailed on EPOLL and URING, OutOfMemory, the `.ASYNC` error mapping keeps every condition name, loopback echo until canceled |
| `udp/datagram/address.zig` | IPv4-mapped and native IPv6 round-trip, big-endian port, parseBind and its ParseFailed cases |
| `udp/datagram/Datagram.zig` | keeps the payload view and the sender port, an empty payload |
| `udp/datagram/PortableSink.zig` | keeps the socket and io |
| `udp/datagram/socket.zig` | open binds, clears IPV6_V6ONLY, sets SO_REUSEPORT, two sockets share a port, BindFailed on a taken port and a non-local address, ParseFailed on a host name, buffer sizes |
| `udp/datagram/gso.zig` | control message layout, groupLen limits, probe, sendSegments on the wire and on a bad descriptor |
| `udp/datagram/RecvBatch.zig` | slot layout, OutOfMemory frees the rest, recv, recvNow on an empty socket, the receive timeout, RecvFailed on a bad descriptor, truncation to the slot, the private error mapping |
| `udp/datagram/SendBatch.zig` | queue, reserve, and commit limits, OutOfMemory frees the rest, flush with sendmmsg, GSO, a portable sink, and a ring, SendFailed on a bad descriptor, the private error mapping |
| `udp/dispatch/WorkerCtx.zig` | failSetup sets failed and stops the group, stopped follows the shared flag |
| `udp/dispatch/async.zig` | socket and batch errors keep their condition name, ParseFailed, BindFailed, OutOfMemory, loopback echo until canceled on both loops, a full batch flushed mid-handler |
| `udp/dispatch/epoll.zig` (Linux) | workerCount, socket errors keep their condition name, ParseFailed, BindFailed, OutOfMemory, serveWorker echoes, returns once stop is set, fails setup without memory |
| `udp/dispatch/uring.zig` (Linux) | workerCount, ring constants, parseMultishot edges, one-shot receive, socket errors keep their condition name, ParseFailed, BindFailed, OutOfMemory, serveWorker echoes, returns once stop is set, fails setup without memory |

### zix.Uds

Since 0.6.x these tests live in each source file under `src/zix/uds/` and run through `src/zix/test.zig` (`zig build zix-unit_edge-test`). They also cover what the old integration, behaviour, and edge UDS files did. The client tests land with `zix.Client.Uds`.

| Module | Coverage |
| :- | :- |
| `uds/Uds.zig` | the exported names, ServerConfig identity, HandlerFn shape, echoHandler matches HandlerFn, an empty path rejected through the namespace |
| `uds/Config.zig` | defaults (kernel_backlog 128, max_recv_buf 4096, timeouts 0, logger null), explicit overrides, the u31 and u32 max, an empty path kept by the record |
| `uds/frame.zig` | 4-byte big-endian header, round-trip, frames in order, an empty payload, TooLarge, Closed on a truncated header or payload, WriteFailed |
| `uds/handler.zig` | echoHandler echoes frames in order, an empty frame, a payload at the 4096 cap, closes past the cap, returns when the peer closes or on a truncated header |
| `uds/serve.zig` | msToTimeval, applyConnTimeout (Linux), logSystem, PathInvalid, ListenFailed, a loopback echo, the socket file removed on cancel, which accept errors mean out of resources |
| `uds/Server.zig` | PathEmpty, handler and timeouts kept, MaxRecvBufZero, ListenFailed, PathInvalid, error mapping, `run()` echoes a frame over a real socket (Linux) |

### zix.Channel

| Module | Coverage |
| :- | :- |
| `channel/Channel.zig` | in-file tests: init defaults, ring tail arithmetic, capacity 1, FIFO wrap, slice / struct / zero-size element types, TypeMismatch on send and recv, Closed after close, drain after close, blocked send and recv resume (`std.Io.concurrent`), close wakes a waiting recv, two OS threads pass 100 items |
| `utils/socket/path.zig` | in-file tests: separator per platform, absolute and repeatable path, directory kept in the path, PathTooLong on a small buffer, clear on a missing or stale file |

### zix.Fix

Since 0.6.x these tests live in each source file under `src/zix/tcp/fix/` and run through `src/zix/test.zig` (`zig build zix-unit_edge-test`). They also cover what the old integration, behaviour, and edge FIX files did. The client tests land with `zix.Client.Fix`.

| Module | Coverage |
| :- | :- |
| `tcp/fix/Config.zig` | the caller address, comp_id, and dispatch model kept, every default (kernel_backlog 1024, workers 0, worker_stack_size_bytes 512 KiB, reuseport_cbpf false, uring_send_buf_size 64 KiB, uring_max_conns_per_worker 65536, default_heartbeat_secs 30, timeouts 0, logger null) |
| `tcp/fix/ServeOpts.zig` | every default (logger null, default_heartbeat_secs 30, timeouts 0, handler null) |
| `tcp/fix/wire.zig` | SOH 0x01, VERSION FIX.4.2, MAX_FIELDS 64, MAX_MSG_SIZE 8192 |
| `tcp/fix/tag.zig` | header, trailer, and session values follow the FIX spec, the highest listed value is NoLegs, an unlisted value round trips |
| `tcp/fix/msg_type.zig` | session, FIX 4.0, 4.2, and 4.3 values follow the FIX spec, FIX 4.4 values are two characters |
| `tcp/fix/Field.zig` | keeps tag and value, accepts an unlisted tag |
| `tcp/fix/BuildField.zig` | keeps tag and value, accepts an empty value |
| `tcp/fix/parser.zig` | findMessageEnd (empty, no tag 10, unterminated tag 10, one message, the first of two), trailerStart, parseFields (every pair, values borrow the buffer, a trailing field without SOH skipped, an empty value, non-numeric and past u16 tags are BadTag, past the output is TooManyFields, an exact fill), getField (found, the first of a repeated tag, absent), seqNum (read, missing, non-numeric) |
| `tcp/fix/checksum.zig` | empty is 0, the sum wraps at 256, a known value, verify accepts a match and a value without leading zeros, rejects a wrong, missing, unterminated, non-numeric, or past 255 value |
| `tcp/fix/builder.zig` | the checksum verifies, the message parses back, it ends where findMessageEnd says, the exact bytes of a Heartbeat, BodyLength from tag 35 through the SOH before tag 10, a tampered byte fails, a small buffer, a body past MAX_MSG_SIZE, and no room for tag 10 are MessageTooLarge |
| `tcp/fix/clock.zig` | wallClockNs past 2020 and not going backwards across a sleep, monotonicMs non-decreasing and advancing across a sleep |
| `tcp/fix/Session.zig` | starts at sequence 1 and logged off, remember stores, an empty CompID stays logged off, a later CompID replaces, 64 bytes kept, past MAX_COMP_ID refused |
| `tcp/fix/Answer.zig` | close defaults to false, keeps a closing reply |
| `tcp/fix/admin.zig` | isAdmin for the four session messages and not for application messages, Logon swaps the CompIDs, the default HeartBtInt, a CompID past the cap is CompIdTooLong, Logout closes, Heartbeat with and without TestReqID, TestRequest answered with a Heartbeat, echo strips the session header, each reply takes the next sequence, a reply past the buffer is MessageTooLarge, idle sends TestRequest then Logout |
| `tcp/fix/Request.zig` | getField found, missing, and on no fields |
| `tcp/fix/Response.zig` | sendMessage is byte-identical to buildMessage, advances the sequence, marks sent, a dead peer is BrokenPipe, past MAX_MSG_SIZE is MessageTooLarge |
| `tcp/fix/Context.zig` | no deadline never expires, withTimeout sets a future deadline and leaves the original untouched, setTimeout mutates in place, a past deadline is expired, a huge timeout saturates, ARENA_BYTES 4096 |
| `tcp/fix/handler.zig` | invokeHandler passes the fields, an error with nothing sent is answered with a Reject, no Reject after an answer, a swallowed error gets nothing, a Reject without MsgSeqNum refers to 0, runHandler passes the peer, sets no deadline without a timeout and one with a timeout |
| `tcp/fix/router.zig` | dispatch calls the matching handler, no match and no MsgType are ignored, route_slice, a route timeout sets a deadline, no timeout keeps none, a timeout tightens a wider deadline and never widens a tighter one |
| `tcp/fix/writer.zig` | writeAllDirectFD delivers every byte and a closed peer is BrokenPipe, writeAllFD through io (small and past the io buffer), a closed peer, with a sink, with a failed sink |
| `tcp/fix/RespSink.zig` | starts empty, append stages, an exact fill does not flush, a flush before overflow, an oversize append goes direct after the staged bytes, an empty flush writes nothing, a failed direct write sets failed |
| `tcp/fix/serve.zig` | serveConn over a socket pair: Logon echo Logout, Heartbeat and TestRequest answered, a bad checksum and no MsgType close, a peer close ends the session, no message end within the buffer is MessageTooLarge, router dispatch after Logon, a message before Logon is echoed, heartbeat silence sends TestRequest then Logout, silence before Logon closes, the idle timeout closes, a CompID past the cap is CompIdTooLong |
| `tcp/fix/RingResult.zig` | defaults to nothing consumed and open, keeps a closing pass |
| `tcp/fix/ring.zig` (Linux) | processRing answers a batch into the sink, keeps a partial tail, closes after Logout and on a bad checksum, routes after Logon, consumes nothing without a whole message, heartbeatTick sends TestRequest then Logout, is a no-op before Logon and with hb_ms 0 |
| `tcp/fix/log.zig` | logSystem writes to the attached logger, falls back to std.log, logWith writes to the given logger and falls back to std.log |
| `tcp/fix/ConnArgs.zig` | keeps the connection and comp_id |
| `tcp/fix/connection.zig` | dispatchConn serves a Logon and Logout, swallows a session error, setNoDelay turns the option on |
| `tcp/fix/dispatch/async.zig` | serves one session (loopback, then cancel), ResolveFailed, ListenFailed, which accept errors mean out of resources |
| `tcp/fix/dispatch/epoll.zig` (Linux) | workerCount, setNonBlock on a bad fd, ResolveFailed, ListenFailed, failSetup, workerMain serves one session, serves sessions one after another, returns once stop is set, `acceptAll` reports `MFILE` when out of descriptors |
| `tcp/fix/dispatch/UringWorker.zig` (Linux) | user_data round trip (every field, a negative fd), heartbeatTimespec, dispatch (stages a batch, keeps a partial message, closes after Logout, clears the sink), init and deinit, service over a loopback listener, the heartbeat timer sends TestRequest then Logout (skipped without io_uring), an accept out of descriptors arms a timeout, a lost client re-arms at once |
| `tcp/fix/dispatch/uring.zig` (Linux) | workerCount, failSetup, ResolveFailed, ListenFailed, workerMain serves a session and stops (skipped without io_uring) |
| `tcp/fix/Server.zig` | PortNotConfigured, config and handler kept, null handler echoes, deinit is safe, serveOpts copies the knobs, IOCP, KQUEUE, and EPOLL off Linux are DispatchModelUnsupported, ResolveFailed on every model, ListenFailed, the error translation tables, ASYNC loopback: session echo, trading NewOrderSingle, a malformed checksum closes, no message end closes |
| `tcp/fix/Fix.zig` | the exported names, ServerConfig and DispatchModel identity, wire constants, Tag and MsgType values, a built message parses back, HandlerFn and Router shapes, serveConn and ServeOpts identity, wallClockNs past 2020, no Client yet, a zero port rejected through the namespace |

### zix.Http2

| Module | Coverage |
| :- | :- |
| `tcp/http2/frame.zig` | PREFACE is the 24-byte preface, type / flag / error code / settings id values follow RFC 7540, `MAX_FRAME_SIZE_LIMIT` is the largest u24, header round trip / big endian / largest length and stream id, reserved bit dropped, unknown frame type passes through |
| `tcp/http2/FrameHeader.zig` | keeps its fields, holds the largest length and stream id |
| `tcp/http2/writer.zig` | `writeAllFD` delivers data / marks the stream answered / empty data writes nothing, `writeAllDirectFD` leaves the mark alone / closed peer BrokenPipe, `writeFrameHeaderFD` sends 9 bytes, `sendResponseFD` bodyless END_STREAM on HEADERS / small body one DATA / at `SEND_STAGE_BODY_MAX` one DATA / past the stage vectored / past the max frame size split / marks answered / content-type past the scratch BufferFull, `sendResponseEncodedFD` closed peer BrokenPipe, write hook defaults to null / takes `writeAllFD` bytes / marks the stream answered / without a context writes to the socket, `writeAllDirectFD` skips the hook, `sendResponseFD` vectored body goes to the hook |
| `tcp/http2/reader.zig` | `readOnceFD` returns what arrived / 0 after close, `recvExact` fills / empty buffer / short is Closed, `readFrameHeader` parses / cut short is Closed |
| `tcp/http2/control.zig` | `sendSettingsFD` empty / each param / past 24-bit TooManySettings, `sendSettingsAckFD` ACK no payload, `sendPingAckFD` echoes, `sendGoawayFD` last stream and code, `sendRstStreamFD` targets the stream, `sendWindowUpdateFD` increment / top bit clear, closed peer BrokenPipe |
| `tcp/http2/hpack/Header.zig` | keeps its fields, holds an empty value |
| `tcp/http2/hpack/HuffSym.zig` | keeps its fields, holds the longest 30-bit code |
| `tcp/http2/hpack/huffman_table.zig` | known codes for space, `a`, byte 255, every code fits its bit length |
| `tcp/http2/hpack/static_table.zig` | index 0 empty, index 2 `:method GET`, index 8 `:status 200`, index 16, last index, every name lowercase |
| `tcp/http2/hpack/huffman.zig` | ascii and every byte round trip, RFC 7541 C.4.1 / C.4.2 vectors, empty input, OutputTooSmall on encode and decode, padding past 7 bits / long run of ones InvalidCode |
| `tcp/http2/hpack/integer.zig` | RFC 7541 C.1.1 / C.1.2 vectors, decode ignores representation bits, round trip across prefix sizes, UnexpectedEOF empty and mid-continuation, Overflow past 64 bits, BufferFull |
| `tcp/http2/hpack/DynamicTable.zig` | add is index 1, newest first, 32-byte overhead, bytes copied, out of range null, eviction past max_size, oversize entry empties, `evictTo` 0 empties, compaction keeps entries readable, full byte buffer skips |
| `tcp/http2/hpack/HpackDecoder.zig` | indexed `:method GET`, RFC 7541 C.3.1 and C.4.2, literal without indexing, output in scratch, size update evicts, `evictTo` forwards, InvalidIndex (unknown, 0), TooManyHeaders, ScratchFull, UnexpectedEOF, InvalidCode |
| `tcp/http2/hpack/HpackEncoder.zig` | exact static match one byte, static name index, literal name, name ignores case, round trip through decoder, past Huffman scratch plain literal, BufferFull (full, empty) |
| `tcp/http2/hpack/RespPrefix.zig` | same triple matches, other status / content-encoding does not, empty triple matches |
| `tcp/http2/hpack/response_block.zig` | matches `writeHeader` byte for byte, cached prefix same bytes / re-encodes length, content-encoding, null length omits content-length, round trip through decoder, five-digit status, long content-type bypasses cache, small dst BufferFull |
| `tcp/http2/ServeOpts.zig` | defaults, explicit limits |
| `tcp/http2/Stream.zig` | `open` resets and sets the id, `appendBody` accumulates / past the cap appends nothing / accepts an empty payload, `headerList` covers `header_count` |
| `tcp/http2/UpgradeHead.zig` | `settings` defaults to empty |
| `tcp/http2/stream_state.zig` | `IDLE` is the zero value, tag names match the enum |
| `tcp/http2/stream_slot.zig` | `claim` first free entry / past the cap returns null, `find` live entry / skips a freed entry, `requestInFlight` unended stream / all ended / empty table |
| `tcp/http2/declared.zig` | `LENGTH` carries the byte count, `ABSENT` and `BROKEN` are distinct |
| `tcp/http2/stream_body.zig` | no content-length is whole, exact count only, zero with a body, not a bare decimal, past u64, too many digits, repeated equal counts once, disagreeing values, case-insensitive name |
| `tcp/http2/stream_invoke.zig` | `buildRequest` pseudo-headers and fallback, whole body reaches the handler, short body is reset |
| `tcp/http2/handler.zig` | error with nothing answered becomes one 500, no second response after an fd or `Response` answer, swallowed error gets nothing, context carries opts and peer frame size, context carries the configured logger / null without one, zero timeout leaves no deadline, access record written / skipped without a logger |
| `tcp/http2/cache.zig` | ttl defaults, key never zero, key separates bodies, miss without a cache, store then hit, another path misses, empty path stores nothing, miss without an io, `effectiveCacheEntries` no ceiling keeps the count / caps to the ceiling / loose ceiling keeps the count / tiny ceiling 1 / zero value bytes counts as 1, `installWorker` off clears / on installs the slot, `uninstallWorker` clears the slot |
| `tcp/http2/upgrade.zig` | `headerValue` case and trim / skips request line / missing, `isH2cUpgrade` any case / another protocol / no header, `decodeSettings` valid / malformed / too large, `requestLine` split and fallback, `parseHead` method, target, and settings / no HTTP2-Settings empty, `accept` answers 101 / 400 without h2c / head too large / peer closed mid-head |
| `tcp/http2/serve.zig` | `serveConn` prior knowledge / bad preface GOAWAY / h2c upgrade stream 1, short body reset, matching body served, body past the stream buffer 413, unfinished hang-up GOAWAY, idle hang-up no GOAWAY, PING ACK |
| `tcp/http2/send_best_effort.zig` | `goaway` code, `rstStream` stream and code, `windowUpdate` increment, `sendTooLarge` 413 with END_STREAM, a closed fd is ignored |
| `tcp/http2/frame_payload.zig` | `headerBlock` padding and priority strip / no flags / padding past the payload / empty padded, `dataBlock` padding strip / no flags / padding past the payload |
| `tcp/http2/peer_settings.zig` | `apply` valid max frame size / out of range keeps the last / HPACK table size / reports the initial window / null without it / ignores a partial parameter, `sendServerSettings` one SETTINGS frame / closed fd BrokenPipe |
| `tcp/http2/mux/conn_outcome.zig` | `keep_alive` and `close` are distinct |
| `tcp/http2/mux/mux_phase.zig` | starts awaiting the preface |
| `tcp/http2/mux/MuxStream.zig` | idle defaults, `reset` keeps the pooled buffers, `open` sets id and send window, `appendBody` fills exactly / past the buffer appends nothing, `headerList` empty before decode |
| `tcp/http2/mux/stream_pool.zig` | `acquire` sizes the buffers, release then acquire reuses the same stream reset, a too small pooled stream is replaced, two borrows are distinct |
| `tcp/http2/mux/MuxConn.zig` | `init` awaits the preface, `init` without an upgrade stream, `rbuf` holds one frame past the floor, `claimSlot` peer window / past `max_streams` null, `releaseSlot` frees for reuse, slots pooled across connections, `requestInFlight` open / ended, `setPeerInitialWindow` delta, `compact` empty / partial frame / room left |
| `tcp/http2/mux/flow.zig` | `pumpBody` paces by the send window / caps at the peer max frame size / no window parks all / no end leaves the stream open / broken socket parks the rest, `resumeStream` not parked keeps the slot, `resumeAll` drains every parked stream |
| `tcp/http2/mux/send_stream.zig` | unmetered without a mux connection, parks past the send window with the full content-length, empty body END_STREAM on HEADERS, unknown stream unmetered, header block too large RST `INTERNAL_ERROR` |
| `tcp/http2/mux/mux_upgrade.zig` | h2c head 101 / opens stream 1 / applies HTTP2-Settings, target past the stream scratch 400, `serveUpgradeStream` answers stream 1 once / does nothing without an upgrade, non-h2c 400 and close, partial head waits, head filling the buffer closes |
| `tcp/http2/mux/mux_dispatch.zig` | whole request reaches the handler with `active_conn` set, short body reset before the handler, parked response keeps its slot, `hangupGoaway` in flight GOAWAY / idle nothing / parked nothing |
| `tcp/http2/mux/frame_loop.zig` | GET served, partial frame waits, accept-encoding reaches the handler, CONTINUATION completes / unknown stream closes, interleaved streams served, WINDOW_UPDATE resumes, connection grant alone leaves a stream parked, every parked stream resumes, SETTINGS initial window / max frame size, DATA at the peer default frame size, PING ACK / wrong size, WINDOW_UPDATE wrong size, frame past the cap, HEADERS stream 0 / reused id / past `max_streams`, DATA past the buffer 413 / exactly filling served / unknown stream, content-length short / past / never arrives / matching, RST_STREAM reaps a parked slot, peer GOAWAY closes, unknown frame ignored |
| `tcp/http2/mux/process.zig` | `onReadable` prior knowledge served / hang-up mid-request GOAWAY / non-blocking idle keeps alive, bad preface GOAWAY, partial preface waits, fewer bytes than the peek wait, `processRing` runs frames after the preface, h2c upgrade then preface reaches h2, h2c upgrade answers stream 1 after the preface, upgrade and preface in one read reach h2, stream 1 HEADERS after the upgrade refused, bad preface after the upgrade closes |
| `tcp/http2/Config.zig` | required fields, explicit dispatch model, worker / buffer / stream and frame defaults, response cache off, logger null, `handler_timeout_ms` zero, static serving off, `serveOpts` carries the stream and frame / buffer / cache knobs / handler timeout / public dir / keeps the defaults |
| `tcp/http2/ConnEntry.zig` | starts outside a registry, keeps its socket |
| `tcp/http2/ConnRegistry.zig` | register (appends, insertion order), deregister (first, middle, twice, unknown), pop (oldest, empty), shutdownAll ends a registered connection / on an empty registry closes it, Closed after shutdownAll |
| `tcp/http2/Context.zig` | init keeps fd and stream id, logger defaults to null, no static dir and 16 KiB frame, no deadline at start, `withTimeout` zero expired / future not expired / original untouched, `withDeadline` past expired, `setTimeout` replaces the deadline |
| `tcp/http2/Request.zig` | `splitPath` path and query / no query / trailing `?`, `header` case-insensitive / pseudo-header / missing, `queryParam` value / valueless / missing / empty query, `queryParams` pairs / skips empty / empty / out of memory, `pathSegments` split / root / out of memory |
| `tcp/http2/Response.zig` | 200 and no content type by default, `setStatus`, `setContentType`, `send` matches `writer.sendResponseFD` / records sent and bytes_written / closed peer BrokenPipe, `sendJson`, `sendText`, `sendNoContent` 204 |
| `tcp/http2/Server.zig` | init keeps its inputs and the dispatch model, deinit without a logger, port 0 `PortNotConfigured` / checked before the model, `IOCP` / `KQUEUE` not supported, `EPOLL` / `URING` off Linux not supported / accepted on Linux, unsupported model rejected before `public_dir`, missing `public_dir` `PublicDirNotFound`, `gatePublicDir` empty / file / existing directory, `installStaticCache` without `public_dir` / ttl 0 / owns the table it builds, `dispatchError` maps ResolveFailed / ListenFailed / SetupFailed, `dispatchTlsServeError` maps AcceptFailed, `ASYNC` unresolvable ip `ResolveFailed`, `dispatchEpollError` and `dispatchUringError` map ResolveFailed / ListenFailed / setup failures, `EPOLL` / `URING` unresolvable ip `ResolveFailed` |
| `tcp/http2/log.zig` | `logSystem` writes to the attached logger / falls back to std.log without a logger, logWith writes to the given logger and falls back to std.log |
| `tcp/http2/CoalesceSink.zig` | defaults empty, `reset` drops staged bytes, `append` stages small writes / past the buffer flushes first, `flush` sends in order / nothing staged writes nothing, closed peer sets failed |
| `tcp/http2/coalesce.zig` | `beginCoalesce` installs the hook, `endCoalesce` removes the hook / reports a failed write, a batch leaves as one write |
| `tcp/http2/dispatch/async.zig` | `acceptAction` stops on cancel / pauses when descriptors or memory run out / retries after an aborted connection, `workerCount` set count / 0 falls back to the CPU count, `setNonBlock` empty read would block, `serveOne` answers and parks / closes a hung-up connection, `run` dispatch signature / unresolvable ip `ResolveFailed` / frees a served connection / busy connections do not hold a new one / returns cleanly on cancel / keeps accepting after running out of descriptors / stop shuts down a connection that stays open |
| `tcp/http2/dispatch/epoll.zig` | `workerCount` explicit / zero at least 1, `setNonBlock` sets O_NONBLOCK, `serveEvent` answers one request / removes the write hook / HUP close / peer hang-up close, `acceptAll` nothing pending / registers a connection, `closeConn` frees the slot, `run` unresolvable ip `ResolveFailed` / off Linux `Unsupported`, worker serves one connection end to end, `acceptAll` reports `MFILE` when out of descriptors |
| `tcp/http2/dispatch/uring.zig` | `user_data` round trip / negative fd, `workerCount` explicit / zero at least 1, `handleAccept` registers / error leaves the table empty, `handleRecv` answers one request / removes the write hook / hang-up closes / stale generation ignored, `run` unresolvable ip `ResolveFailed` / off Linux `Unsupported`, worker serves one connection end to end, an accept out of descriptors arms a timeout, a lost client re-arms at once |
| `tcp/http2/Http2.zig` | exposes the engine types, `HandlerFn` takes the trio, `HpackEntry` is `Header`, exposes `sendResponseStreamFD`, frame header round trip, `DEFAULT_WINDOW_SIZE` 65535, `MAX_PAYLOAD` 16384, shares the dispatch model, Huffman round trip |
| `tcp/http2/router.zig` | builds at comptime, exact match, EXACT over PREFIX, longest PREFIX, PREFIX on the bare path, PREFIX past a segment boundary 404, unknown path Not Found, static off with empty `public_dir`, static fallback serves a file / marks the response sent |
| `tcp/http2/static.zig` | `zeroCopyAllowed` sentinel fd refused / real fd on Linux, `rangeAsk` FULL (none, malformed) / UNSATISFIABLE / PARTIAL, `renderContentRange` and `encodeHead` / `encodeUnsatisfiable` small buffer, `serve` traversal / missing / directory / past `PUBLIC_PATH_MAX` false, HEADERS plus DATA, MIME type, chunked at the frame size, empty file END_STREAM on HEADERS, 206 Content-Range / range length, open-ended range, 416 / END_STREAM on HEADERS, malformed Range 200, range chunked at the frame size, cache off, cached 206 repeat hit, cached brotli sibling, `acquireHit` resident when zero copy is refused / unread for sendfile, `fallback` without a root / root path / strips the slash, write hook set: `zeroCopyAllowed` refuses / `acquireHit` takes resident bytes / resident body framed through the hook / brotli sibling through the hook |

### zix.Grpc

| Module | Coverage |
| :- | :- |
| `tcp/http2/grpc/status.zig` | each code maps to its canonical value, each canonical value maps back to its code, OK is the zero value, unknown code past 16 / max u8 keeps its value |
| `tcp/http2/grpc/frame/GrpcPrefix.zig` | keeps its fields, holds the largest message length |
| `tcp/http2/grpc/frame/prefix.zig` | round trip keeps the message length / compress flag, length is big-endian, max u32 length round trips, any non-zero flag byte reads as compressed, reads only the first 5 bytes, 4 bytes / empty body TooShort |
| `tcp/http2/grpc/frame/reply_block.zig` | `HEADERS_PROTO_BLOCK` decodes to status 200 and the default content-type, `TRAILER_OK_BLOCK` decodes to grpc-status 0, both match the dynamic encoder |
| `tcp/http2/grpc/frame/builder.zig` | HEADERS with END_HEADERS, default type copies the cached block, other type decodes to status and type, gzip HEADERS carries grpc-encoding gzip, DATA length counts the prefix, prefix holds the message length, compress sets flag 1, `MAX_DATA_MSG_LEN` fills u24, OK trailer copies the cached block, trailer carries status and message, empty message omits grpc-message, max u8 status encodes 255, error carries status 200 and content-type, error ends the stream, out too small / block past the scratch BufferFull, length past `MAX_DATA_MSG_LEN` Overflow |
| `tcp/http2/grpc/frame/send.zig` | HEADERS frame written, DATA writes prefix then message, empty message sends the head only, trailer ends the stream, error includes `content-type` header, message past the scratch BufferFull, closed peer BrokenPipe |
| `tcp/http2/grpc/frame/gzip.zig` | round trip restores the message, decompressed prefix has flag 0, large message round trips whole, empty message round trips, uncompressed message passes through, mixed messages keep their order, empty body / short tail writes nothing, message past the body / max u32 length TruncatedBody, malformed gzip DecompressFailed, out too small BufferTooSmall, output starts with the gzip magic, headroom fits incompressible data, out too small CompressFailed |
| `tcp/http2/grpc/proto/wire_type.zig` | ids match the protobuf encoding |
| `tcp/http2/grpc/proto/varint.zig` | 1 is one byte, 300 is two bytes, max u64 is `MAX_LEN` bytes, round trip across sizes, decode stops at the first final byte, encode into empty buf / past the buf BufferFull, empty / truncated input UnexpectedEOF, 10th byte past bit 0 / 11 bytes Overflow |
| `tcp/http2/grpc/proto/field.zig` | string encodes tag, length, and bytes, empty string zero length, int32 150 varint field, negative int32 10 value bytes, double round trip positive / negative, string / int32 / double / empty buf BufferFull |
| `tcp/http2/grpc/proto/ProtoField.zig` | holds a varint field, payload points into the source |
| `tcp/http2/grpc/proto/MessageReader.zig` | empty buf null, reads a string / varint / double / I32 field, reads fields in order, LEN past the buf / max u64 LEN / short I64 / short I32 / cut varint UnexpectedEOF, group wire type UnknownWireType, tag past 64 bits Overflow, field number past u32 FieldNumberTooLarge |
| `tcp/http2/grpc/timeout.zig` | each unit scales to nanoseconds, leading zero keeps the value, `MAX_DIGITS` digits accepted, largest minutes value fits u64, empty / unit without digits InvalidFormat, past `MAX_DIGITS` TooManyDigits, non-numeric / plus / minus / underscore InvalidNumber, zero / all zero digits NotPositive, unknown unit / lowercase s InvalidUnit, hours past u64 Overflow |
| `tcp/http2/grpc/window.zig` | stream window is 16 MiB, stream window fits the RFC9113 max, connection bump is 1 GiB, replenish threshold is below the bump |
| `tcp/http2/grpc/GrpcPath.zig` | keeps both parts |
| `tcp/http2/grpc/path.zig` | `parsePath` splits service and method, keeps a nested service, without a service / trailing slash / without a leading slash / too short / empty service null, `headerPath` finds the path, without a path falls back to root |
| `tcp/http2/grpc/content_type.zig` | proto, json, no subtype is PROTO, header name is case-insensitive, non gRPC value / without the header UNKNOWN |
| `tcp/http2/grpc/encoding.zig` | `headersHaveGzipEncoding` sees gzip, ignores identity, false without the header, `headersAcceptGzip` finds gzip in a list, false without gzip, `maybeDecompressBody` without gzip keeps the body, gunzips a compressed message, malformed falls back to the body |
| `tcp/http2/grpc/deadline.zig` | `tighter` without a current takes the candidate, keeps the earlier, `tightenMs` zero leaves the deadline, sets a future deadline, keeps an earlier deadline, `computeDeadline` without budgets null, takes the server budget, takes a tighter grpc-timeout, keeps a tighter server budget, ignores a malformed grpc-timeout |
| `tcp/http2/grpc/cache.zig` | starts without a cache, `setCache` keeps the ttl, key is never zero, key separates distinct paths / bodies, key is stable, `nowMillis` does not go back, `installWorker` off clears the cache / on installs the slot / honors the memory ceiling, `uninstallWorker` clears the slot |
| `tcp/http2/grpc/ServeOpts.zig` | stream and frame / buffer / handler defaults, response cache off |
| `tcp/http2/grpc/Stream.zig` | defaults to IDLE and empty, `open` resets the request, `appendBody` collects the body, past the cap copies nothing, `headerList` covers the decoded headers |
| `tcp/http2/grpc/stream_slot.zig` | `claim` takes the first free entry, past the cap null, `find` returns the live entry, skips a freed entry, `requestInFlight` sees an unended stream, false when every stream ended / on an empty table |
| `tcp/http2/grpc/ReplyStage.zig` | `append` keeps bytes until flush, `flush` writes the staged bytes, overflow flushes and keeps buffering, chunk past the buffer writes straight through, a dead peer sets failed, flush with nothing staged keeps failed clear |
| `tcp/http2/grpc/ConnReader.zig` | `take` serves buffered bytes in order, `ensure` compacts a full buffer, past the buffer TooLarge, peer close mid-read Closed |
| `tcp/http2/grpc/ConnMutex.zig` | `create` starts unlocked with one reference, lock then unlock frees the lock, `retain` adds a reference, `streamingActive` follows the counter |
| `tcp/http2/grpc/Context.zig` | `init` keeps fd, stream id, and body, `recvMessage` empty body null, reads one / two messages in order, past the body null, starts without a deadline, `withTimeout` zero expired / future not expired, `withDeadline` in the past expired, `setTimeout` replaces the deadline, `sendHeaders` stages HEADERS once, unary reply stages HEADERS, DATA, and trailer, `finish` before a message is trailers-only, `finishIfOpen` closes an open call, leaves a finished call alone, a failed stage / dead peer BrokenPipe, content_type past the scratch BufferFull, gzip reply sets the compress flag, streaming packs many messages into one DATA frame, pack respects the frame cap, message past the pack gets its own frame, small DATA frame is one write, DATA past the inline cap is two writes, `serveCached` without a cache / with an empty path misses, `sendCached` stores and `serveCached` replays |
| `tcp/http2/grpc/Request.zig` | `header` is case-insensitive, absent null, `recvMessage` reads through the context |
| `tcp/http2/grpc/Response.zig` | `sendMessage` forwards to the context, `finish` forwards the status, a dead stage BrokenPipe, `serveCached` without a cache misses |
| `tcp/http2/grpc/handler.zig` | `invoke` calls the handler once, an error with the call open closes it with INTERNAL, an error after finish keeps the handler status, `rpcStart` without a logger null, `writeRpcRecord` without a logger writes nothing |
| `tcp/http2/grpc/router.zig` | `Route` timeout_ms zero, is_server_streaming false, `dispatch` calls the matching handler, sets the route deadline, keeps a tighter deadline, unknown path UNIMPLEMENTED, `route_slice` exposes the table, `routeIsStreaming` reads the route flag, unknown path false |
| `tcp/http2/grpc/DispatchTask.zig` | `copyHeaders` points headers at the copy, keeps a static table string, past the task scratch refuses, `copyBody` copies the body, past the task buffer refuses, `groupIo` takes the pool when set, without a pool takes the worker io, `spawn` runs the handler on a task, on a pool frees its task, on a busy pool does not run the call inline, without a free thread answers UNAVAILABLE, holds one conn_mutex reference per call |
| `tcp/http2/grpc/stream_dispatch.zig` | `dispatchInline` answers in one reply, `dispatchWhole` resets a short body, serves a whole body, streaming route runs on a task |
| `tcp/http2/grpc/serve.zig` | `serveConn` prior knowledge answers one call, ends a streaming call before it returns, bad preface GOAWAY, h2c upgrade answers stream 1, unknown method UNIMPLEMENTED, short body reset, matching body served, body past max_body RESOURCE_EXHAUSTED, frame past max_frame_size GOAWAY, hang-up with a call unfinished GOAWAY, idle hang-up without GOAWAY, PING ACK with the same payload |
| `tcp/http2/grpc/Config.zig` | keeps the required fields, keeps an explicit dispatch model, worker / buffer / stream and frame defaults, handler_timeout_ms zero, compress off, response cache off, logger null, keeps the largest port / kernel backlog, `serveOpts` carries the stream and frame / buffer / handler / cache knobs |
| `tcp/http2/grpc/ConnEntry.zig` | starts outside a registry, keeps its socket |
| `tcp/http2/grpc/ConnRegistry.zig` | register (appends, insertion order), deregister (first, middle, twice, unknown), pop (oldest, empty), shutdownAll ends a registered connection / on an empty registry closes it, Closed after shutdownAll |
| `tcp/http2/grpc/server.zig` | `init` keeps the config, port 0 `PortNotConfigured` / checked before the model, `EPOLL` / `URING` off Linux and `IOCP` not supported, unresolvable ip `ResolveFailed` (ASYNC, and EPOLL / URING on Linux), `dispatchError` maps SetupFailed, `dispatchEpollError` / `dispatchUringError` mapping, `dispatchTlsServeError` maps AcceptFailed |
| `tcp/http2/grpc/log.zig` | `logSystem` writes to the attached logger / falls back to std.log without a logger, logWith writes to the given logger and falls back to std.log |
| `tcp/http2/grpc/dispatch/async.zig` | `acceptAction` stops on cancel / pauses when descriptors or memory run out / retries after an aborted connection, `workerCount` set count / 0 falls back to the CPU count, `setNonBlock` empty read would block, `Worker.serveOne` answers a call and parks / closes a hung-up connection, `run` unresolvable ip `ResolveFailed` / frees a served connection / busy connections do not hold a new one / returns cleanly on cancel / keeps accepting after running out of descriptors / stop shuts down a connection that stays open |
| `tcp/http2/grpc/dispatch/epoll.zig` (Linux) | `workerCount` explicit / zero, `setNonBlock`, `serveEvent` answers one call / HUP and ERR close / peer hang-up closes, `acceptAll` registers a pending connection / nothing pending, `closeConn` frees the slot, `run` unresolvable ip `ResolveFailed` / off Linux `Unsupported`, worker serves one call end to end over a real socket, `acceptAll` reports `MFILE` when out of descriptors |
| `tcp/http2/grpc/dispatch/uring.zig` (Linux) | `user_data` round trip and negative fd, `workerCount` explicit / zero, `handleAccept` registers / error leaves the table empty, `handleRecv` stages the reply and sends it on the ring / idle hang-up closes / hang-up mid-request sends GOAWAY before close / stale generation ignored, `handleSend` partial send resends the rest / error closes, `run` unresolvable ip `ResolveFailed` / off Linux `Unsupported`, worker serves one call end to end over a real socket, an accept out of descriptors arms a timeout, a lost client re-arms at once |
| `tcp/http2/grpc/Grpc.zig` | exposes the engine types, `HandlerFn` takes the trio, `Server.init` builds a server for a Router, `Status` keeps the code values, `writePrefix` round trip through `readPrefix`, `encodeString` reads back through `MessageReader`, `parseTimeout` seconds as nanoseconds, `parsePath` splits service and method, shares the dispatch model |
| `tcp/http2/grpc/mux/stream_pool.zig` | `acquire` sizes the buffers, release then acquire reuses the same stream reset, an acquired stream is off the freelist, a too small pooled stream is replaced, two borrows are distinct |
| `tcp/http2/grpc/mux/settings_frame.zig` | frame is 33 bytes, header is SETTINGS on stream 0, carries `max_streams` / the gRPC stream window / `max_frame_size`, push disabled |
| `tcp/http2/grpc/mux/stage_frame.zig` | `append` stages header then payload / empty payload header only, `windowUpdate` carries the increment, `goaway` carries last stream and code, `rstStream` carries stream and code |
| `tcp/http2/grpc/mux/tcp_cork.zig` | a socket pair refuses TCP_CORK, a TCP socket takes it |
| `tcp/http2/grpc/mux/MuxConn.zig` | `init` awaits the preface / stage uses its own buffer / builds the server SETTINGS, `rbuf` holds one frame past the floor, `claimSlot` opens a stream / past `max_streams` null, `findSlot` misses an unknown stream, `releaseSlot` frees for reuse, slots pooled across connections, `requestInFlight` true while open / false once ended, `compact` resets empty / moves a partial frame / leaves room alone |
| `tcp/http2/grpc/mux/mux_upgrade.zig` | h2c head 101 / moves to await_preface2, non-h2c 400 and close, partial head waits, head filling the buffer closes |
| `tcp/http2/grpc/mux/mux_dispatch.zig` | `dispatch` stages a unary reply, a streaming reply packs messages in one DATA, `dispatchWhole` resets a short / overlong body / serves a matching body, `hangupGoaway` mid-request GOAWAY / idle nothing |
| `tcp/http2/grpc/mux/frame_loop.zig` | SETTINGS ACK and window bump, SETTINGS ACK stages nothing, PING ACK, short PING / frame past max `FRAME_SIZE_ERROR`, partial frame waits, HEADERS on stream 0 `PROTOCOL_ERROR`, whole call dispatched and slot freed, CONTINUATION completes / unknown stream `PROTOCOL_ERROR`, reused id `STREAM_CLOSED`, past `max_streams` `REFUSED_STREAM`, DATA past `max_body` RESOURCE_EXHAUSTED / later DATA `STREAM_CLOSED`, short content-length reset, RST_STREAM frees the slot, peer GOAWAY closes |
| `tcp/http2/grpc/mux/process.zig` | `onReadable` prior knowledge served / mid-request hang-up GOAWAY / idle hang-up no GOAWAY / h2c upgrade then preface, `processRing` stages without writing / partial preface waits / bad preface GOAWAY |
| `tcp/http2/grpc/client.zig` | `refAllDecls` + behavioral: `GrpcClient.connect` port zero -> `error.ZixPortNotConfigured` |

### zix.Http3

Since 0.6.x these tests live in each source file under `src/zix/udp/http3/` and run through `src/zix/test.zig` (`zig build zix-unit_edge-test`). They also cover what the old integration, behaviour, and edge HTTP/3 files did. The QUIC, QPACK, and Huffman layers are pure-Zig from the RFCs, so each carries the spec's own worked example as an in-file test. There is no HTTP/3 client, so no test drives a live server over the wire.

| Module | Coverage |
| :- | :- |
| `udp/http3/clock.zig` | wallClockNs is past 2020, nowUs is non-decreasing, nowUs advances across a sleep |
| `udp/http3/Config.zig` | keeps the caller address and model, the UDP knobs keep their defaults, the QUIC knobs keep their defaults, the request stream knobs follow reassembly, TLS, logger, and static default to off, a raised request stream ceiling reaches the pool, zero pending streams gives an empty pool |
| `udp/http3/content_encoding.zig` | has the three codings, identity is the first coding |
| `udp/http3/Context.zig` | no deadline is never expired, withTimeout sets a future deadline, withTimeout leaves the original untouched, setTimeout mutates the deadline in place, a past deadline is expired, a huge timeout saturates instead of wrapping, defaults to no static root and no pin, ARENA_BYTES is 4096 |
| `udp/http3/handler.zig` | a bare handler fills the response, content-encoding follows accept-encoding, the body and its count reach the handler, an error with nothing sent is 500, an error after send keeps the response, Context carries the stream, deadline, root, and pin, the stack arena serves the handler, an allocation past the arena is 500 |
| `udp/http3/Http3.zig` | Server builds from a handler, ServerConfig is the Config record, DispatchModel is the shared model, ContentEncoding keeps the old tag names, Router builds a dispatch handler, primitive namespaces keep their member names, tls modules are the tlz exports |
| `udp/http3/log.zig` | logSystem writes to the attached logger, logSystem below the console level writes nothing, logSystem without a logger falls back to std.log, writeAccessRecord names the engine and an IPv4 peer, writeAccessRecord files a 404 at WARN with an IPv6 peer, writeAccessRecord without a logger writes nothing |
| `udp/http3/PathParam.zig` | holds a name and value, accepts an empty value |
| `udp/http3/Request.zig` | without a body nothing is received or missing, a short body reports more received than held, defaults to empty authority and accept-encoding |
| `udp/http3/Response.zig` | defaults to an unsent 200 text/plain, send sets the body and marks it sent, setStatus keeps the status, setContentEncoding keeps the coding, an empty send is still sent |
| `udp/http3/router.zig` | matchParam captures a parameter, matchParam captures two parameters, matchParam rejects too few segments, matchParam rejects too many segments, matchParam rejects an empty param value, matchParam stops past the store, countParams counts each param segment, pathParam is null for an unknown name, dispatch matches an exact route, dispatch ignores the query string, dispatch reads a path param, dispatch picks the longest prefix, a prefix matches only at a segment boundary, dispatch answers 404, sizes the param store to the largest route, sizes the param store to zero without a param route, dispatch captures more than 8 params, an unmatched path is served from the static cache, an unmatched path without a file answers 404, a routed path stays ahead of the static fallback, a static path with the cache off answers 404, dispatch hands the handler the request body, a partly arrived body lets the handler answer 400, a bodyless request is not incomplete |
| `udp/http3/Server.zig` | init stores its inputs, run with port zero is PortNotConfigured, run without TLS is TlsRequired, IOCP is DispatchModelUnsupported, KQUEUE is DispatchModelUnsupported, a missing public_dir is PublicDirNotFound, a file as public_dir is PublicDirNotADirectory, a bad address is ResolveFailed, installStaticCache without public_dir owns nothing, installStaticCache with TTL 0 owns nothing |
| `udp/http3/static.zig` | contentEncodingFor maps only what the wire can carry, serve declines without a cache, serve fills the response and keeps the pin, the body outlives the handler frame, serve picks a precompressed sibling, serve rejects traversal, serve declines a missing file, serve holds one pin and releasePin returns it, a released pin lets the entry be re-resolved, an in-flight body survives an in-place rewrite, fallback without public_dir declines, fallback on the root path declines, fallback strips the leading slash, releasePin tolerates null and no cache, serve declines a file past SNAPSHOT_MAX_BYTES, serve sends a file at SNAPSHOT_MAX_BYTES, serve sends a zero-byte file as an empty body, an in-flight body survives a truncation, serve declines an absolute or empty path, two responses share one snapshot and pin it twice |
| `udp/http3/quic/Ack.zig` | keeps the first range |
| `udp/http3/quic/AckRange.zig` | keeps both bounds |
| `udp/http3/quic/AckTracker.zig` | holds a hole then fills it, a jump past 64 restarts the window, a packet older than the window is ignored, a duplicate leaves the mask unchanged, the largest u64 packet number is recorded |
| `udp/http3/quic/aead_id.zig` | has the three TLS 1.3 AEADs, names follow the cipher suites |
| `udp/http3/quic/AesKeys.zig` | fromSecret is deterministic, key and hp differ by label |
| `udp/http3/quic/AntiAmplification.zig` | allows exactly three times the received bytes, sent bytes use up the budget, a validated address lifts the cap, nothing received allows nothing |
| `udp/http3/quic/AppKeys.zig` | keeps both directions apart |
| `udp/http3/quic/ChaChaKeys.zig` | fromSecret follows RFC 9001 A.5 |
| `udp/http3/quic/close.zig` | parses the QUIC variant, the application variant has no frame type, another frame type is ProtocolViolation, a reason past the payload is Truncated, closeTransition follows RFC 9000 10.2, closeTransition rejects an illegal event, draining sends nothing, isStatelessReset matches the trailing token, isStatelessReset rejects another tail, isStatelessReset below 21 bytes is false, resetSizeAllowed stays below three times, initialDatagramValid holds the 1200-byte floor |
| `udp/http3/quic/close_event.zig` | has the three events, timeout is the last event |
| `udp/http3/quic/close_state.zig` | has the four RFC 9000 10.2 states, open is the first state |
| `udp/http3/quic/CongestionController.zig` | starts in slow start, slow start adds the acked bytes, a congestion event halves the window, avoidance adds one datagram per window, persistent congestion collapses to the minimum, a configured window starts above the RFC ceiling, a tiny window floors at the minimum, the event floors at the minimum window |
| `udp/http3/quic/ConnClose.zig` | keeps every field |
| `udp/http3/quic/Connection.zig` | init derives the RFC 9001 A.1 client key, the 3x cap applies before validation, a huge initial window saturates, sendDatagramSize takes the smallest limit, sendDatagramSize never goes below 1200, reserveSendStream reports full past MAX_SEND_STREAMS, reserveSendStream returns the tracked slot, replenishBidiStreams keeps the grant ahead, replenishMaxData keeps the grant ahead, onAckFrame samples RTT at the acked largest, onAckFrame rewinds a stream on loss, an acked range does not rewind the stream, an ACK drains flight and grows the window, a loss is one congestion event, a ring overwrite reclaims in-flight bytes, a ring overwrite drains the stream's unacked, a stream retires once sent and acked, a lost tail keeps the stream retransmittable, onAckFrame resets the PTO backoff, a PTO recovers a lost tail without an ACK, onMaintenance evicts a silent peer, loss never evicts a live peer, an idle peer is evicted with bytes in flight, a draining peer is evicted at once, nothing in flight is a healthy rest, releaseAllStaticPins clears every pin, a stream being answered or assembled holds its credit, a window of one grants the next stream once, sendStreams shrinks once the last stream retires, hasRangeRoom skips a tracked slot and is false on a full ring, an acked packet gives its copy back, a lost packet keeps its copy, a PTO marks an unanswered packet lost, releaseAllReplies empties the ring, a Handshake ACK gives an RTT sample and the slot back, flightDue waits for the Probe Timeout |
| `udp/http3/quic/ConnId.zig` | fromSlice keeps the bytes, eql compares the bytes, a prefix is not equal, fromSlice cuts past 20 bytes, an empty ID is valid |
| `udp/http3/quic/ConnIdPool.zig` | counts the active IDs, past the limit is ConnectionIdLimitError, retiring keeps the count within the limit, a lower Retire Prior To is ignored |
| `udp/http3/quic/crypto.zig` | initialSecrets follows RFC 9001 A.1, Initial keys follow RFC 9001 A.1, client Initial protection follows RFC 9001 A.2, Retry tag follows RFC 9001 A.4, key update secret follows RFC 9001 A.5, ChaCha20 short header protection follows RFC 9001 A.5, AEAD limits follow RFC 9001 6.6, a tampered tag fails to open, a changed header fails to open, aeadNonce of packet 0 is the IV |
| `udp/http3/quic/CryptoStream.zig` | in order frames read back whole, bytes past a gap wait for it, overlapping frames read back once, a frame up to the buffer end fits, a frame past the buffer is CryptoBufferExceeded, a huge offset is CryptoBufferExceeded, a full buffer reads back 4096 bytes |
| `udp/http3/quic/demux.zig` | put then find returns each value, finds every entry at capacity, put past the capacity is null, addAlias resolves a second ID to the same entry, remove drops the entry and its alias, remove of an absent ID is false, a freed slot is reused on the next put, a removed entry keeps its probe chain intact, an emptied table clears its tombstones, at walks the live slots only, addAlias on a full index adds nothing |
| `udp/http3/quic/endpoint.zig` | has the two roles, server is the second role |
| `udp/http3/quic/flight.zig` | transport parameters carry the checked connection IDs, EncryptedExtensions length matches its body, EncryptedExtensions carries ALPN h3 and the parameters, holds the four messages in order, the transcript ends through the server Finished, a certificate past the buffer is null, the longest chain tlz accepts is built, a small output buffer is null |
| `udp/http3/quic/flow.zig` | parseAck resolves one range, parseAck resolves a gap into a second range, parseAck reads the ECN counts of type 0x03, parseAck scales the delay by the exponent, a first range past largest is FrameEncodingError, a gap below zero is FrameEncodingError, past 16 ranges keeps the 16 largest, past 16 ranges still consumes the whole frame, parseAck cut inside the ranges is Truncated, parsePathData reads both frame types, pathValidates rejects a changed echo, parsePathData on another type is WrongType, parsePathData below 9 bytes is Truncated |
| `udp/http3/quic/FlightPacket.zig` | a new packet waits to be sent, markSent keeps the latest number |
| `udp/http3/quic/FlowLimit.zig` | consume up to the limit keeps the highest offset, past the limit is FlowControlError, advertise raises the limit, a smaller advertisement is ignored |
| `udp/http3/quic/frame.zig` | coalesces a PADDING run, parses PING, parses CRYPTO, a bare STREAM frame runs to the payload end, a full STREAM frame keeps offset, length, and FIN, an unknown type is FrameEncodingError, a non-minimal type is ProtocolViolation, an empty NEW_TOKEN is FrameEncodingError, a CRYPTO length past the payload is Truncated, an empty payload is Truncated, a huge CRYPTO length is Truncated, framePermittedIn follows RFC 9000 Table 3, framePermittedIn rejects an unknown type |
| `udp/http3/quic/frame_kind.zig` | a STREAM frame keeps its fields, PING carries no payload |
| `udp/http3/quic/HandshakeFlight.zig` | an ACK drops only its own space, an ACK past the last sent number is ignored, a packet never sent is not acknowledged, a packet overtaken by an ACK is due, a Probe Timeout makes every packet due, a second Probe Timeout waits twice as long, an empty flight has no timer, a repeated ClientHello skips fresh packets, a full flight refuses one more, releases give every slot back |
| `udp/http3/quic/HandshakeKeys.zig` | keeps both directions apart |
| `udp/http3/quic/InitialKeys.zig` | a server discards on a processed Handshake packet, a client discards on a sent Handshake packet |
| `udp/http3/quic/InitialSecrets.zig` | keeps the three secrets apart |
| `udp/http3/quic/key_action.zig` | has the three outcomes, ok is the first outcome |
| `udp/http3/quic/keyschedule.zig` | handshakeKeys follows the RFC 8448 trace, handshakeKeys is deterministic, handshakeKeys splits the directions, another transcript gives other keys, applicationKeys splits the directions |
| `udp/http3/quic/KeyUsage.zig` | AES asks a key update at the confidentiality limit, no key update at the limit closes, ChaCha20 disregards the confidentiality limit, closes at the integrity limit |
| `udp/http3/quic/LongHeader.zig` | keeps every field |
| `udp/http3/quic/Maintenance.zig` | defaults to nothing to do |
| `udp/http3/quic/NewConnId.zig` | keeps every field |
| `udp/http3/quic/Opened.zig` | keeps the number and the payload |
| `udp/http3/quic/packet.zig` | packetNumberLength follows RFC 9000 A.2, packetNumberLength without an ack sizes from zero, decodePacketNumber follows RFC 9000 A.3, decodePacketNumber keeps numbers below half a window, decodePacketNumber crosses the 1-byte boundary, parseLongHeader splits every field, parseLongHeader with Fixed Bit 0 is FixedBitZero, parseLongHeader with a 21-byte CID is ConnectionIdTooLong, parseLongHeader on a short header is WrongHeaderForm, parseLongHeader past the DCID is Truncated, parseShortHeader splits every field, parseShortHeader with Fixed Bit 0 is FixedBitZero, parseShortHeader on a long header is WrongHeaderForm, parseShortHeader shorter than the DCID is Truncated, firstPacketLen splits an Initial from the packet behind it, firstPacketLen of a Handshake packet has no Token, firstPacketLen of a short header is the rest, firstPacketLen with a Length past the end is the rest, firstPacketLen without a Length is the rest |
| `udp/http3/quic/ParsedFrame.zig` | keeps the frame and its length |
| `udp/http3/quic/protection.zig` | opens the RFC 9001 A.2 client Initial, sealInitial round trips through openInitial, sealHandshake round trips through openHandshake, sealShort round trips through openShort, openShort rebuilds a truncated number past 256, openShort without the largest fails past 256, openInitial on random ciphertext is Decrypt, openInitial on a Handshake packet is NotInitial, openHandshake on an Initial is NotHandshake, openShort on a long header is NotShort, a packet shorter than the sample is Truncated, a token length past the packet is Truncated, Fixed Bit 0 on an Initial is FixedBitZero, an output buffer below the ciphertext is Truncated, sealing into a small buffer is Truncated, a payload below the sample is Truncated, SHORT_SEAL_OVERHEAD_MAX covers a 20-byte DCID |
| `udp/http3/quic/quic_tls.zig` | quicKey derives the RFC 9001 A.1 client Initial key, quicKey derives the RFC 9001 A.5 ChaCha20 key, tlsVersionAcceptable holds the TLS 1.3 floor, DEFAULT_ZERO_RTT rejects 0-RTT |
| `udp/http3/quic/recovery.zig` | the RFC 9002 constants hold, packetLost by the packet threshold, packetLost never for the largest acked or later, packetLost by the time threshold, lossTimeThreshold floors at the granularity, computePto follows RFC 9002 6.2.1, ptoWithBackoff doubles per timeout, initialWindow follows RFC 9002 7.2, minimumWindow is two datagrams, nowUs is the http3 clock |
| `udp/http3/quic/recv_event.zig` | has the six events, recv_stream is the first event |
| `udp/http3/quic/recv_state.zig` | has the six RFC 9000 3.2 states, recv is the first state |
| `udp/http3/quic/ReplyPool.zig` | hold copies the payload, a full pool holds nothing more, a released slot is reused, a payload past the slot size is refused, every failed allocation is OutOfMemory |
| `udp/http3/quic/RetryKeyNonce.zig` | keeps the key and the nonce |
| `udp/http3/quic/RttEstimator.zig` | the first sample resets the estimate, a later sample follows RFC 9002 5.3, the delay is not subtracted below min_rtt, a confirmed handshake caps the delay, before confirmation the delay is not capped |
| `udp/http3/quic/send_event.zig` | has the five events, send_stream is the first event |
| `udp/http3/quic/send_state.zig` | has the six RFC 9000 3.1 states, ready is the first state |
| `udp/http3/quic/SendStream.zig` | complete once every byte is sent, an empty stream is complete |
| `udp/http3/quic/SentRange.zig` | defaults to an empty entry, a lost entry stays busy |
| `udp/http3/quic/SentRangeInfo.zig` | keeps every field |
| `udp/http3/quic/serverhello.zig` | the packet opens to a CRYPTO ServerHello, both sides reach the same shared secret, the keys follow the CH and SH transcript, a hello without an X25519 share is null, a short X25519 share is null, an all-zero client share is null, a small output buffer is null, buildServerHello gives the frame the Initial carries, buildServerHello into a small buffer is null |
| `udp/http3/quic/ServerHello.zig` | keeps the frame and the shared secret |
| `udp/http3/quic/ServerInitial.zig` | keeps the packet and the shared secret |
| `udp/http3/quic/ShortHeader.zig` | keeps every field |
| `udp/http3/quic/space.zig` | has the four version-1 spaces, keeps the RFC 9000 12.5 order |
| `udp/http3/quic/stream.zig` | streamType follows RFC 9000 Table 1, streamType of the largest ID is server_uni, clientInitiated reads the low bit, unidirectional reads the second bit, sendTransition follows RFC 9000 Figure 2, sendTransition rejects an illegal event, recvTransition follows RFC 9000 Figure 3, recvTransition rejects an illegal event, parseNewConnectionId reads a whole frame, a zero CID length is FrameEncodingError, a 21-byte CID length is FrameEncodingError, Retire Prior To past the sequence is FrameEncodingError, a body cut before the reset token is Truncated, a body cut before the length is Truncated |
| `udp/http3/quic/stream_type.zig` | has the four RFC 9000 Table 1 types, the tag is the two low ID bits |
| `udp/http3/quic/transport_params.zig` | parse reads the two flow limits, parse keeps the defaults of absent ids, parse reads max_udp_payload_size, max_udp_payload_size below 1200 is clamped, ack_delay_exponent past 20 is clamped, max_ack_delay does not set the exponent, a length past the body ends the walk, a huge length does not overflow, fromClientHello without the extension is null, fromClientHello finds the extension, fromClientHello on another message is null, fromClientHello on a cut hello is null |
| `udp/http3/quic/TransportParams.zig` | defaults follow RFC 9000 18.2 |
| `udp/http3/quic/Varint.zig` | keeps the value and the length |
| `udp/http3/quic/varint.zig` | decodes the RFC 9000 A.1 samples, decodes a non-minimal two-byte form, empty input is Truncated, a cut 8-byte form is Truncated, encodes the RFC 9000 A.1 samples, length steps at the RFC 9000 Table 4 bounds, the largest value round trips |
| `udp/http3/quic/ZeroRttPolicy.zig` | a rejecting policy processes no 0-RTT, an accepting policy signals early_data |
| `udp/http3/h3/ControlStream.zig` | SETTINGS first then any frame, a second stream is StreamCreationError, another first frame is MissingSettings |
| `udp/http3/h3/DecodedRequest.zig` | defaults to an empty unfinished body |
| `udp/http3/h3/Field.zig` | keeps the name and the value |
| `udp/http3/h3/frame_type.zig` | values follow RFC 9114 7.2, has the seven RFC 9114 frames |
| `udp/http3/h3/FrameWalk.zig` | walks whole frames, a frame past the bytes is cut, a cut header ends the walk, a huge declared length is cut |
| `udp/http3/h3/Framing.zig` | defaults to the first response of a connection |
| `udp/http3/h3/GoawayTracker.zig` | equal or lower identifiers pass, a higher identifier is IdError |
| `udp/http3/h3/h3.zig` | the stream type values follow RFC 9114 6.2, the frame per stream matrix follows RFC 9114 7.2, requestFrameTransition follows RFC 9114 4.1, DATA before HEADERS is unexpected, a well formed request passes, CONNECT needs only the authority, a well formed response passes, a request without method is malformed, an uppercase name is malformed, a pseudo field after a regular one is malformed, a connection specific field is malformed, an unknown pseudo field is malformed, a response with a request field is malformed, Content-Length must equal the DATA sum, frameSendableBy follows the push direction, isReservedErrorCode matches the grease range |
| `udp/http3/h3/http3_error.zig` | values follow RFC 9114 8.1, has the seventeen codes |
| `udp/http3/h3/MaxPushIdTracker.zig` | a growing limit passes, a lower limit is IdError |
| `udp/http3/h3/message_kind.zig` | has the two kinds, response is the second kind |
| `udp/http3/h3/ParsedStream.zig` | defaults to offset 0 without FIN |
| `udp/http3/h3/request.zig` | streamBytes sums every stream past other frames, parseRequest reads method and path past an ACK, parseRequest reads accept-encoding from static entry 31, parseRequest without a request stream is null, parseRequests keeps each stream ID, parseStreamFrame reads FIN and the offset, parseStreamFrame with a length past the payload is null, parseStreamFrame on another frame type is null, a POST body in one frame is whole, a body without FIN is not whole, a split body delivers the first frame and counts both, a GET without body is whole, a frame past the stream start is a continuation, parseStreamPieces returns the head and the continuation, parseStreamPieces skips uni streams, decodeStreamRequest reads reassembled bytes, decodeAssembledRequest joins several DATA frames, decodeAssembledRequest keeps the body inside the buffer, decodeAssembledRequest reports a cut DATA frame short, trailers close a joined body as whole, both decodes agree on a single frame body, DATA before HEADERS is null, a cut DATA frame is delivered short, coalesced requests keep their own body, a HEADERS without :path is null, an overlong QPACK integer is null, skipFrame walks the control frames, skipFrame on an unknown or cut frame is null, an empty DATA frame is a whole body, trailers in the same packet keep the body whole, a body that fills the datagram is delivered whole |
| `udp/http3/h3/request_state.zig` | has the three positions, initial is the first position |
| `udp/http3/h3/response.zig` | carries SETTINGS and a HEADERS DATA reply, ACK leads and CONNECTION_CLOSE follows, lean framing carries only the request stream, buildAckRanges writes a range per hole, buildAckRanges without the largest bit writes nothing, buildAckRanges below 32 bytes writes nothing, buildAckRanges fits 31 ranges, buildAckRanges past the buffer stops inside it, buildAck past the buffer writes nothing, buildMaxStreams rides the response, buildMaxData rides the response, a lean response carries no credit frame, a body past the buffer is null, a tiny buffer is null, buildStreamPrefix sizes the DATA header to the body, content-encoding is one indexed field line, an unlisted status is a literal, never 200, static statuses stay one indexed byte, a status outside 100 to 599 is sent as 500, buildStreamPrefix spells an unlisted status out, buildMaxStreamData raises one stream's limit, writeStreamFrame past the buffer writes nothing, writeStreamFrame with pos past the buffer writes nothing |
| `udp/http3/h3/role.zig` | has the two sides, client is the first side |
| `udp/http3/h3/StreamFrame.zig` | defaults to an uncut frame |
| `udp/http3/h3/StreamPiece.zig` | a continuation has no request |
| `udp/http3/h3/StreamRequest.zig` | keeps the stream ID and the request |
| `udp/http3/h3/qpack/decoder_instruction.zig` | keeps the payload, has the three kinds |
| `udp/http3/h3/qpack/DynamicTable.zig` | insert counts the size, a full table evicts the oldest, an entry past the capacity is EncoderStreamError, a 65th live entry is EncoderStreamError, setCapacity evicts down to the new size, evictOldest on an empty table is a no-op, maxEntries is capacity over 32 |
| `udp/http3/h3/qpack/DynEntry.zig` | keeps the name and the value |
| `udp/http3/h3/qpack/Field.zig` | keeps the name and the value |
| `udp/http3/h3/qpack/huffman.zig` | decodes the RFC 7541 C.4 sample, decodes a path with digits and symbols, every symbol round trips, an empty input decodes to nothing, a full output is null, zero padding is null, padding past 7 bits is null, the EOS code is null |
| `udp/http3/h3/qpack/IndexedFieldLine.zig` | keeps every field |
| `udp/http3/h3/qpack/IntResult.zig` | keeps the value and the length |
| `udp/http3/h3/qpack/LiteralNameRef.zig` | keeps every field |
| `udp/http3/h3/qpack/qpack.zig` | decodePrefixedInt follows RFC 7541 C.1, encodePrefixedInt follows RFC 7541 C.1, a 62-bit value round trips, a cut continuation is Truncated, ten continuation bytes are IntegerOverflow, the static table follows RFC 9204 Appendix A, staticEntry past the table is null, decodeIndexedFieldLine reads static entries, a literal first bit is NotIndexed, encodeStaticIndexedFieldLine writes the index, decodeLiteralNameRef reads the value, a value past the input is Truncated, an indexed first byte is NotLiteralNameRef, encodeStaticLiteralNameRef round trips, encodeStaticLiteralNameRef writes RFC 9204 bytes |
| `udp/http3/h3/qpack/qpack_dynamic.zig` | entrySize adds the 32-byte overhead, encodeRequiredInsertCount follows RFC 9204 4.5.1.1, decodeRequiredInsertCount rebuilds the count, an impossible count is DecompressionFailed, a count without a table is DecompressionFailed, resolveBase follows RFC 9204 4.5.1.2, encodes the decoder instructions, decodes the decoder instructions, an increment of zero is DecoderStreamError, a cut instruction is Truncated |
| `udp/http3/h3/qpack/qpack_error.zig` | values follow RFC 9204 6, has the three codes |
| `udp/http3/h3/qpack/StreamRegistry.zig` | opens one stream of each type, a second encoder stream is StreamCreationError, a second decoder stream is StreamCreationError, other stream types are ignored |
| `udp/http3/h3/reassembly/feed.zig` | refused carries no slot, has the three outcomes |
| `udp/http3/h3/reassembly/PendingStream.zig` | insert grows the contiguous prefix, a gap holds the prefix back, bytes past the buffer are dropped, complete needs FIN and the prefix, replenishStreamData grants past half the window, clear returns the slot to idle |
| `udp/http3/h3/reassembly/Pool.zig` | a body in a later packet joins its head, bytes past a gap wait for it, a retransmitted frame is not doubled, one stream ID on two connections stays apart, a body past the slot is cut and counted, a configured slot size holds a larger body, a slot size below the minimum is raised, no pending streams refuses every stream, a new stream is refused while every slot moves, a stale slot is taken after STALE_US, the credit grows ahead of the stream, the credit follows what the client sent, a request head takes an orphan fragment's slot, a failed allocation frees what was opened, heldBy counts the streams of one connection |
| `udp/http3/h3/reassembly/reassembly.zig` | the default size is above the minimum, a stale slot waits two seconds |
| `udp/http3/serve/event.zig` | has the eight outcomes, carries the ClientHello length |
| `udp/http3/serve/handshake.zig` | completeClientHello waits for the declared length, a ClientHello without TLS sends only the ServerHello, a TLS context sends the flight and sets 1-RTT keys, a retransmitted Initial sends nothing more, an incomplete ClientHello waits, a short header datagram is ignored, a flight past the 3x budget waits then resumes, a lost packet goes out again under a new number, a full pool sends the flight untracked, dropping a connection gives its flight back |
| `udp/http3/serve/maintenance.zig` | applyStreamCredit raises both limits, a smaller MAX_STREAM_DATA never lowers the limit, a truncated MAX_DATA stops the walk, applyAcks feeds an ACK into onAckFrame, CONNECTION_CLOSE moves to draining, sweepMaintenance removes an idle connection, sweepMaintenance sends a timed out ServerHello again |
| `udp/http3/serve/pump.zig` | copyStreamSlice spans prefix and body, copyStreamSlice of the prefix only, pumpLimit caps at window, cap, and flow control, pumpLimit with more in flight than the window adds nothing, streamContentLen adds the prefix, windowCap saturates a huge datagram size, sealAndQueue queues one packet and records the range, sealAndQueue at the last packet number sends nothing, pumpStream sends a body across packets, pumpStream stops at the stream credit, pumpStream without credit sends nothing, packStreamFrame seals a full packet and starts over, a full ring stops the pump before a range is lost, a lost reply goes out again under a new number, an ACK only packet is not tracked, a reply without a free copy still goes out |
| `udp/http3/serve/ready.zig` | has the three outcomes, a hold without a slot is null |
| `udp/http3/serve/respond.zig` | takeReadyRequest serves a whole request unheld, takeReadyRequest holds a request until FIN, a held request hands back its slot for credit, a refused head is overloaded, a refused frame without a head is dropped, a whole request is served without a pool slot, a raised stream size serves the body whole, buildRequest hands over the body and its counts, a bodyless request without FIN is incomplete, a bad Huffman path decodes to empty, highestBidiId skips unidirectional streams, handlerDeadline is null without a timeout, a body past the slot is served short and cut, a slot sized past the body serves it whole |
| `udp/http3/serve/serve.zig` | processDatagram demuxes an Initial by DCID, a junk Initial fails to decrypt, an empty datagram is ignored, an unknown short header is only demuxed, an unknown Handshake packet opens no connection, a sealed ClientHello Initial is parsed, a partial ClientHello reports the packet number, sendSlotSize caps at the send ceiling, openReassemblyPool follows the config, a handshake then a GET queues a response, streamWindow caps at the send slots, a Handshake ACK retires the whole flight, a Handshake packet without an ACK retires the ServerHello, a CONNECTION_CLOSE in a Handshake packet drains, a repeated ClientHello sends the flight again, every packet of a datagram is served, a partial ClientHello counts as activity |
| `udp/http3/dispatch/async.zig` | BUSY_WAKE_MS is the maintenance interval, run with a non-IP address is ResolveFailed, run on a non-local address is BindFailed, openState without memory is OutOfMemory, openSendBatch sizes slots for the send ceiling |
| `udp/http3/dispatch/epoll.zig` (Linux) | workerCount keeps an explicit count, workerCount of 0 follows the available CPUs, BUSY_WAIT_MS is the maintenance interval, run with a non-IP address is ResolveFailed, run on a non-local address is ListenFailed, serveWorker returns once stop is set, serveWorker without memory fails setup |
| `udp/http3/dispatch/uring.zig` (Linux) | workerCount keeps an explicit count, RECV_SLOTS fits the ring, TIMEOUT_TAG collides with no other tag, MAINTENANCE_TS is the maintenance interval, parseMultishot recovers the peer and payload, parseMultishot with a cut peer address is null, parseMultishot shorter than the header is null, parseMultishot caps the payload at max_payload, run with a non-IP address is ResolveFailed, run on a non-local address is ListenFailed, serveWorker returns once stop is set, serveWorker without memory fails setup |
| `udp/http3/dispatch/UringTx.zig` (Linux) | activeTailPending gates on a fully submitted buffer, reap matches only its own two tags, setGso reaches both buffers, submitAndSwap waits for the other buffer to drain |
| `udp/http3/dispatch/WorkerCtx.zig` | failSetup sets failed, failSetup stops the group, stopped follows the shared flag, keeps the worker index |
| `udp/http3/dispatch/WorkerState.zig` | open starts with an empty table, open sizes the pool from the config, a failed table allocation is OutOfMemory, a failed pool allocation frees the table, a failed reply pool frees everything before it |

### zix.Webrtc

Every WebRTC layer is written from its own RFC, so each file carries its tests in-file and the
layers with published vectors are pinned byte for byte against them. `zix.Webrtc` exports the
layers as primitives too, so a peer or a test harness can build the other side of the wire.

Since 0.6.x these tests live in each source file under `src/zix/udp/webrtc/` and run through `src/zix/test.zig` (`zig build zix-unit_edge-test`). The dialer tests land with `zix.Client.Webrtc`.

| Module | Coverage |
| :- | :- |
| `udp/webrtc/demux.zig` | `refAllDecls` + behavioral: every first byte routes to its RFC 7983 section 7 kind, including the ranges the RFC 5764 text did not have |
| `udp/webrtc/stun/message.zig` | `refAllDecls` + behavioral: the XOR-MAPPED-ADDRESS vector `192.0.2.1:32853` byte for byte, strict framing (trailing bytes and unpadded final attributes refused), MESSAGE-INTEGRITY over a rewritten header length |
| `udp/webrtc/stun/binding.zig` | `refAllDecls` + behavioral: the RFC 8489 section 6.3.1 request rules, silent discard and a too-small buffer both reporting null |
| `udp/webrtc/ice/*.zig` | `refAllDecls` + behavioral: the RFC 5769 section 2.1 sample request pins the MAC, the CRC and two attribute types at once, USERNAME split with this agent's ufrag first, 487 for every tiebreaker, 400 and 401 unsigned against 420 and 487 signed |
| `udp/webrtc/sctp/*.zig` | `refAllDecls` + behavioral across 20 modules: CRC32c written little endian with the Castagnoli polynomial, gap ack blocks as offsets, missing reports counted below the highest newly acked TSN only, a full 4-way handshake plus data, heartbeat, shutdown and abort between two in-memory associations |
| `udp/webrtc/datachannel/*.zig` | `refAllDecls` + behavioral: the seven payload types, DCEP OPEN and ACK round-trip, stream identifier parity by DTLS role, messages reported ahead of closes, deferred reset processing, two peers talking in memory |
| `udp/webrtc/sdp/*.zig` | `refAllDecls` + behavioral across 18 modules: CRLF and bare LF both read, 34 formats in one video section, media-section lookup ahead of session level, a missing `a=sctp-port` refused, the session id capped at 62 bits, and a candidate written into every carried media section |
| `udp/webrtc/media/*.zig` | `refAllDecls` + behavioral: RFC 3711 B.2 and B.3 and RFC 2202 case 1 pinned byte for byte, the KDF label XORed at byte 7, one profile carrying two tag lengths, ROC estimate kept separate from accept, the SRTCP index stopping rather than wrapping, a late packet sealed under its own index, one index never used for two packets |
| `udp/webrtc/dispatch/*.zig` | `refAllDecls` + behavioral: each model's `pass()` drives a whole session against a real bound socket with `TestPeer`, so a difference between the models is a difference in the loop |
| `udp/webrtc/ServerConfig.zig` / `server.zig` | `refAllDecls` + behavioral: every `run()` rejection in order (port, ICE credentials present, ICE credentials legal, TLS present, key is ECDSA P-256, dispatch model against the platform) |
| `tls/dtls_*.zig` | `refAllDecls` + behavioral: anti-replay checked before the AEAD and updated after, reassembly tracked by bitmap so overlapping fragments are legal, the record sequence carried past the HelloVerifyRequest, RFC 5705 export in its no-context seed form |

### zix.Logger

| Module | Coverage |
| :- | :- |
| `logger/Logger.zig` | no destination writes nothing, `init` creates the day file, every line format and its level, console gates and `console_fd`, rotation at `max_lines`, the `999999` sequence cap suspends and reports once, `ERROR` / `flush` / `deinit` drain, inline drain without a flush thread, eight threads lose and tear no line, a new day gets its own directory and sequence 0, the suspend flag and level masks share no cache line with hot state, `init` frees every buffer when an allocation fails |
| `logger/Config.zig` | every default (`write_buf_size` 128 KB, `max_lines` 1000000), a partial literal keeps the other defaults |
| `logger/Sink.zig` | disabled sink, append and its newline, refuse when full, exact fit and one byte past the cap, swap, pending bytes, idle |
| `logger/Flusher.zig` | stop without a start, passes run until stopped, one final pass on stop, restart after a stop |
| `logger/FileSink.zig` | `writeAll` partial / EINTR / zero / errno / empty, `open` creates the day file, append, a bad `save_path` suspends and reports once |
| `logger/Timestamp.zig` | epoch, known date, leap day, last second of the day, day number, rollover at midnight and back, three digits of milliseconds |
| `logger/format.zig` | a record that fits, overflow mark, exact fit, level labels, status mapping, system record prefix |
| `logger/console_mode.zig`, `logger/dir.zig` | enum values and member count |
| `logger/windows_file.zig` | open failure off Windows, empty path rejected on Windows |

### zix.Utils

| Module | Coverage |
| :- | :- |
| `utils/file.zig` | `refAllDecls` + behavioral: exists reports a present and an absent path, extension returns the suffix after the last dot, save and load round trip, load rejects a file over max_bytes, load names a missing path and a directory, save rejects a path that is too long |
| `utils/Multipart.zig` | behavioral: parses a form field and a file field, getField returns null for an unknown name, keeps file bytes that are CR or LF, accepts a closing boundary without CRLF, keeps content that spells the boundary, skips the preamble, skips a part without a name or without a header end, reads a quoted name when filename comes first, file data borrows the body, parses a body of many parts. Edge: empty body or body without the boundary is a missing boundary, cut body is unterminated, unclosed name quote leaves the part unnamed, allocation failure is out of memory |
| `utils/MultipartField.zig` | holds a file part, a form part has no filename |
| `utils/media_type.zig` | `refAllDecls` + behavioral: `stripParameters` drops a charset parameter, leaves a bare value unchanged, trims the space before a parameter, keeps a multipart boundary out of the result, handles more than one parameter, yields empty for an empty value or a lone semicolon. `equalIgnoreParameters` ignores case, rejects a different subtype, and rejects a prefix that is not the whole type |
| `utils/cache/ResponseCache.zig` | behavioral: stores and expires, rejects a value past the slot cap, `hitSlot` rejects a foreign slice, entry count rounds down to a power of two, a zero size falls back to one slot |
| `utils/cache/CacheSize.zig` | keeps the slot count and value cap, keeps zero values as given |
| `utils/cache/CacheEntry.zig` | keeps the cache and generation, holds the max generation |
| `utils/cache/CacheRegistry.zig` | starts empty and unlocked, lock / unlock / relock, lock excludes another thread, `freeUpTo` frees nothing on empty or below every generation / frees the older generations including the exact one / keeps a newer generation / releases the list only when empty |
| `utils/cache/async.zig` | `acquire` reuses one cache per thread (one per thread, not per call), the acquired cache stores and hits, a failed build is not retried in a generation but is retried in a new one, `reclaim` frees now without an active connection / waits for an active connection / frees nothing the second time / keeps a newer generation, the last `release` frees only after every hold ends, `acquire` after `reclaim` builds a new generation |
| `utils/static/StaticCache.zig` | `init` rounds down to a power of two (zero entries still gives one slot), `acquire` caches the file once and hits read the file bytes, a missing file caches nothing, ttl 0 never touches the table, traversal is null, a precompressed sibling is negotiated, an expired entry is re-opened, a pinned slot survives an expired lookup, a full pinned table is null, a full table sweeps unpinned entries, `release` drops the pin, `acquireMapped` carries resident bytes and maps the chosen sibling |
| `utils/static/StaticCacheRegistry.zig` | starts without a table, ttl 0 is disabled, `install` builds the table, same settings share it, other settings are MISMATCHED, `shutdown` clears the table and is a no-op without one |
| `utils/static/StaticSlot.zig` | a zeroed slot is not live, pin on a dead slot fails, pin / unpin count, pin past the cap is refused, `tryKill` fails while pinned and succeeds unpinned, `isFresh` inside the window and stale at its end, `openVariants` finds the siblings (false without identity), `hit` picks br when accepted and falls back to identity without a sibling |
| `utils/static/StaticVariant.zig` | `open` reads size and type, renders the header, takes the type from type_path, is false for a missing file or a directory, `map` snapshots the bytes (empty file is an empty slice), is false without a file or past SNAPSHOT_MAX_BYTES, `close` clears present |
| `utils/static/StaticHit.zig` | bytes default to null, keeps the chosen encoding |
| `utils/static/StaticSibling.zig` | brotli comes first, gzip second, no identity or deflate sibling |
| `utils/static/cache_path.zig` | `resolve` joins root and path and keeps a nested path, null for an empty path, a leading or inner traversal, an absolute path, or past PUBLIC_PATH_MAX. `hash` is stable, differs per path, never zero |
| `utils/static/cache_header.zig` | `render` starts with the 200 line, states the length, identity carries Vary and no Content-Encoding, br names its coding, a too small buffer is null, the longest shape fits HEADER_MAX. `variantIndex` separates the three codings, deflate falls back to identity |
| `utils/static/cache_descriptor.zig` | the ceiling stays at or above the floor, `fromLimit` takes a quarter, a tiny limit uses the floor, an unknown limit falls back, a huge limit caps at u32 max |
| `utils/static/install_result.zig` | has four outcomes, outcomes are distinct |
| `utils/static/static.zig` | copy path writes the whole body, honours offset and length, loops past the buffer, zero length writes nothing, a failing write is BrokenPipe, a file shorter than the range is FileTruncated. Linux only: zero copy delivers the bytes, honours offset and length, a closed peer is BrokenPipe |
| `utils/dispatch_support.zig` | not ported yet |
| `utils/socket_poll.zig` | not ported yet |
| `utils/counter_scale.zig` | not ported yet |

### multiplexers (src/multiplexers/, internal)

| Module | Coverage |
| :- | :- |
| `multiplexers/ring.zig` | `refAllDecls` + behavioral: io_uring `user_data` round-trip preserves `{ op, gen, fd }`, each `OpKind` variant (`accept` / `recv` / `send` / `timeout` / `close`) decodes back, max generation does not bleed into the fd field |
| `multiplexers/reuseport.zig` | `steeringProgram` loads the cpu / takes the group size modulo / returns the accumulator, `SockFilter` and `SockFprog` C layout, empty group cannot steer, a reuseport listener takes the program |
| `multiplexers/cpu_affinity.zig` | `orderPhysicalCoresFirst` distinct cores first / unique keys keep order / empty list, `maskCpus` lowest first / stops at the out length, `readTopologyValue` missing cpu null, `availableCpuCount` at least 1, `pinToCpu` keeps the thread runnable |

---

## Integration Tests

Source: `tests/integration/`. Each file is a standalone test executable compiled with the `zix` module imported. These tests exercise components wired together against mock inputs, no live socket, no `std.Io` scheduler.

### tests/integration/tcp/

Not wired in 0.6.x. These TCP cases now live in-file, see [Unit Tests: zix.Tcp (raw)](#zixtcp-raw).

### tests/integration/http1/

#### `server_test.zig`

| Test | What it verifies |
| :- | :- |
| `Http1Server.init` valid config, deinit is safe | init succeeds and deinit does not error |
| `Http1Server.init` URING dispatch model | the model is accepted and stored |
| `Http1Server.init` EPOLL dispatch model | the model is accepted and stored |
| `Http1Server.init` URING dispatch model | the model is accepted and stored |

#### `router_test.zig`

| Test | What it verifies |
| :- | :- |
| Router dispatch routes to matching handler | an exact path reaches its handler |
| Router dispatch selects correct route among multiple | the right handler wins with several registered |
| Router dispatch unknown path writes 404 | no match falls through to the 404 |

#### `tls_dual_test.zig`

| Test | What it verifies |
| :- | :- |
| Dual listener EPOLL serves cleartext on port | cleartext leg answers on `port` |
| Dual listener EPOLL serves TLS on tls_port with the same routes | the TLS leg serves the same route table |
| Dual listener URING serves cleartext on port | cleartext leg answers under the ring |
| Dual listener URING serves TLS on-ring on tls_port | the TLS leg runs on the ring |
| Dual listener ASYNC serves cleartext on port | cleartext leg answers on the thread model |
| Dual listener ASYNC serves TLS via the extra accept thread | the TLS leg gets its own accept thread |
| `tls_port` equal to `port` is rejected at run | returns `error.ZixTlsPortConflict` |

#### `static_cache_test.zig`

Drives the real router path over a socketpair, so what is asserted is the bytes a client receives.

| Test | What it verifies |
| :- | :- |
| Router serves an unmatched path from the static cache | 200 with the right content type and body |
| Router still 404s an unmatched path with no file behind it | a missing file is still a 404 |
| Router keeps routed paths ahead of the static cache | a routed handler wins over a file that would shadow it |
| Router repeats a cached file byte for byte across requests | the replayed header and body are identical to the cold response |
| Router serves the same file uncached when no cache is installed | the shipped default still serves through the original path |

### tests/integration/websocket/

#### `websocket_test.zig`

| Test | What it verifies |
| :- | :- |
| `parseFrame` binary opcode | FIN, opcode, payload round-trip |
| `parseFrame` ping with payload | opcode, payload content |
| `parseFrame` pong opcode | opcode |
| `parseFrame` close with empty payload | opcode, zero-length payload |
| Round-trip all opcodes | buildFrame -> parseFrame for text, binary, ping, pong, close |

### tests/integration/udp/

Not wired in 0.6.x. These UDP cases now live in-file, see [Unit Tests: zix.Udp](#zixudp).

### tests/integration/uds/

Not wired in 0.6.x. These UDS cases now live in-file, see [Unit Tests: zix.Uds](#zixuds).

### tests/integration/logger/

#### `logger_test.zig`

| Test | What it verifies |
| :- | :- |
| `Logger.system()` writes line to file | `[component]` tag and message text appear in log file |
| `Logger.access()` writes line to file | method, path, status, bytes all appear in log file |
| Absent UA and origin logged as dash | empty `""` args produce `"-"` in the quoted fields |
| Present UA appears in file | non-empty UA string written as-is |
| 5xx status maps to ERROR level | `access()` with status 500 writes `ERROR` label |
| `anyerror` arg formats correctly | `{}` format of an error value renders the error name |

### tests/integration/fix/

Not wired in 0.6.x. These FIX cases now live in-file, see [Unit Tests: zix.Fix](#zixfix).

### tests/integration/http2/

#### `server_test.zig`

Ports: 18082-18085.

| Test | What it verifies |
| :- | :- |
| `Http2Server.init` and deinit do not error | valid config succeeds, deinit is safe |
| `Http2Server.init` port zero | returns `error.ZixPortNotConfigured` |
| `Http2 HandlerFn` type is a function pointer | `zix.Http2.HandlerFn` assignment compiles |
| Http2 GET / returns Hello World over h2c direct | h2c PRI preface + HEADERS + DATA round-trip returns response body |
| Http2 POST /echo returns request body | POST with body DATA frame, server echoes body back |
| Http2 two sequential streams on same connection | stream IDs 1 and 3 each receive correct responses |
| Http2 h2c upgrade GET / returns Hello World | HTTP/1.1 `Upgrade: h2c` -> 101 Switching Protocols -> h2c response |

### tests/integration/http3/

Not wired in 0.6.x. These HTTP/3 cases now live in-file, see [Unit Tests: zix.Http3](#zixhttp3).

### tests/integration/webrtc/

#### `exchange_test.zig`

The CI exit gate for the engine: a whole session between two in-memory peers, no port and no sleep.
This is what proves the eight sans-I/O layers agree when two independent instances meet.

| Test | What it verifies |
| :- | :- |
| A dialer and an answerer carry a message end to end | ICE, DTLS, SCTP and DCEP all complete, and a payload survives the round trip |
| The answerer nominates the pair the checks came from | an ice-lite agent selects on a verified check, not on a candidate it invented |
| The channel lands on an even identifier because the dialer opened it | the DTLS role decides parity, and getting it wrong is invisible against a peer that shares the mistake |
| Neither peer is left with a deadline it will never meet | every timer the session armed is either met or retired |

### tests/integration/grpc/

#### `server_test.zig`

Ports: 18200-18206.

| Test | What it verifies |
| :- | :- |
| `GrpcServer.init` and deinit do not error | valid config succeeds, deinit is safe |
| `GrpcServer.init` port zero | returns `error.ZixPortNotConfigured` |
| gRPC unary returns greeting | `greetHandler` reads one message, replies `"Hello, world!"` |
| gRPC server streaming sends multiple responses | `echoHandler` sends two messages, client receives both in order |
| gRPC client streaming collects all messages | `collectHandler` buffers three messages, replies with count `"got 3"` |
| gRPC bidirectional echoes each message | `echoHandler` echoes `"ping"` then `"pong"` from two client messages |
| gRPC unknown method returns UNIMPLEMENTED | `dispatchHandler` replies with `GrpcStatus.UNIMPLEMENTED` for unknown path |
| gRPC trailers-only error is received as INVALID_ARGUMENT | `errorOnlyHandler` calls `res.finish(INVALID_ARGUMENT, ...)` without sending data, client receives the error status |
| gRPC two streams on same connection both return OK | two sequential unary RPCs on one connection, both streams receive correct responses |

---

## Behaviour Tests

Source: `tests/behaviour/`. Each file verifies observable API contracts that callers rely on: the "what does this always do" properties.

### tests/behaviour/dispatch/

#### `platform_gate_test.zig`

The cross-engine `DispatchModel` platform contract (ADR-065), asserted once for the whole tree.

| Test | What it verifies |
| :- | :- |
| `DispatchModel` is one shared type | every engine namespace (Tcp, Http, Http1, Http2, Grpc, Fix, Udp, Http3) re-exports the same type |
| `DispatchModel` carries exactly ASYNC, EPOLL, URING | an exhaustive switch with no else prong, so a fourth variant breaks the build |
| the dropped POOL and MIXED names resolve to nothing | `std.meta.stringToEnum` returns null for both |
| backing values are gapless with ASYNC as zero | 0 / 1 / 2, and a zero-init config lands on the portable model |
| `isSupported` accepts ASYNC everywhere | the portable model is never rejected |
| `isSupported` gates EPOLL and URING on the target os | true only on a Linux target |
| the rejected model is named in the log line | `rejectedName` returns the model tag, so an operator sees which one was refused |
| ASYNC config is accepted by every engine | init stores the portable model without starting an accept loop |
| the grpc engine takes the shared model on its Router-typed server | `Grpc.Server.init(Router(&routes), ...)` stores `.ASYNC` |

### tests/behaviour/tcp/

Not wired in 0.6.x. These TCP cases now live in-file, see [Unit Tests: zix.Tcp (raw)](#zixtcp-raw).

### tests/behaviour/http1/

#### `config_test.zig`

| Test | What it verifies |
| :- | :- |
| `dispatch_model` is required and stored as set | the field round-trips |
| `workers` defaults to zero (auto) | zero means auto-size |
| `kernel_backlog` default is 1024 | the shipped default |
| Buffer size defaults | `max_recv_buf` 6 KiB, `compression_max_out` 256 KiB |
| Compression defaults | off, `min_size` 256, `max_out` 256 KiB |
| `DispatchModel` integer backing values | `ASYNC` is the zero value |
| Static cache is off by default | `public_dir_cache_ttl_ms` 0, `public_dir_cache_max_entries` 256 |
| Static cache fields are stored as set | both round-trip |
| Static cache knobs are independent of the response cache knobs | the two caches share no state |

#### `core_test.zig`

| Test | What it verifies |
| :- | :- |
| `parseHead` extracts method, path, and version | the request line is split correctly |
| `parseHead` HTTP/1.1 defaults keep_alive to true | RFC default persistence |
| `parseHead` `Connection: close` disables keep_alive | the header overrides the default |
| `getHeader` returns value case-insensitively | header lookup ignores case |
| `queryParam` returns value for named param | query parsing by name |

#### `query_test.zig`

RFC 10008 QUERY support through the public `zix.Http1` surface.

| Test | What it verifies |
| :- | :- |
| `parseHead` reads QUERY off the request line | the method token survives the parse |
| `Request.method` resolves a QUERY request to QUERY | the typed code, not a fallback |
| A QUERY request is distinguishable from a GET | the defect this closes: unknown tokens used to resolve to GET |
| A QUERY request carries its content like a POST | Content-Length framing and `body()` delivery |
| A QUERY request exposes its declared Content-Type | section 2 needs the handler to read it |
| A QUERY without Content-Type reports no type | the 400 case |
| An unsupported query content type reports no match, never sniffed | section 2.1 forbids guessing from the body |
| Every query content type RFC 10008 names is recognised | sql, jsonpath, graphql, x-www-form-urlencoded, multipart/form-data |
| A QUERY response is never filed under the request cache key | section 2.7, the key carries no content |
| Refusing QUERY leaves GET on the same path cacheable | the refusal is scoped to the method |
| The query content types compose a valid Accept-Query value | section 3, an RFC 9651 sf-list of bare items |
| A method it does not implement draws 501, not a wrong answer | RFC 9110 section 15.6.2 |
| QUERY is implemented, so it parses instead of drawing 501 | the same gate that refuses an unknown method passes QUERY |

### tests/behaviour/websocket/

#### `websocket_test.zig`

| Test | What it verifies |
| :- | :- |
| FIN bit always set | byte[0] & 0x80 for text, binary, ping, pong, close |
| Server frames unmasked | byte[1] & 0x80 == 0 for all opcodes (RFC 6455 5.1) |

### tests/behaviour/udp/

Not wired in 0.6.x. These UDP cases now live in-file, see [Unit Tests: zix.Udp](#zixudp).

### tests/behaviour/uds/

Not wired in 0.6.x. These UDS cases now live in-file, see [Unit Tests: zix.Uds](#zixuds).

### tests/behaviour/fix/

Not wired in 0.6.x. These FIX cases now live in-file, see [Unit Tests: zix.Fix](#zixfix).

### tests/behaviour/logger/

#### `logger_test.zig`

| Test | What it verifies |
| :- | :- |
| `Level` backing values | DEBUG=0 INFO=1 WARN=2 ERROR=3 |
| `ConsoleMode` backing values | OFF=0 DEBUG_ONLY=1 ALWAYS=2 |
| `Config` defaults | console=OFF, console_min_level=INFO, save_path="", save_file="log", save_min_level=INFO, max_lines=1_000_000 |
| `Logger` init and deinit with no save_path | no crash or leak |
| `Logger` flush with no save_path is a no-op | no crash |
| `Http.ServerConfig.logger` defaults to null | `cfg.logger == null` invariant |
| `Http.Context.logger` defaults to null | `ctx.logger == null` invariant |
| `Http.Response.bytes_written` defaults to 0 | `res.bytes_written == 0` after `init()` |

### tests/behaviour/http2/

#### `config_test.zig`

| Test | What it verifies |
| :- | :- |
| `Http2ServerConfig` dispatch_model is required (no default) | caller must set it explicitly |
| `Http2ServerConfig` max_streams defaults to 128 | `max_streams == 128` invariant |
| `Http2ServerConfig` max_frame_size defaults to 16384 | `max_frame_size == 16384` invariant |
| `Http2` HandlerFn can be assigned to a local variable | `zix.Http2.HandlerFn` type assignment compiles |
| `Http2` PREFACE length is 24 | `zix.Http2.PREFACE.len == 24` |
| `Http2` ERR_NO_ERROR is zero | `zix.Http2.ERR_NO_ERROR == 0` |
| `Http2` FLAG_END_STREAM and FLAG_END_HEADERS are distinct | `FLAG_END_STREAM != FLAG_END_HEADERS` |

### tests/behaviour/http3/

Not wired in 0.6.x. These HTTP/3 cases now live in-file, see [Unit Tests: zix.Http3](#zixhttp3).

### tests/behaviour/webrtc/

#### `session_test.zig`

| Test | What it verifies |
| :- | :- |
| A peer answers a connectivity check before anything is negotiated | ICE runs ahead of DTLS, so a check is answered on a peer with no session yet |
| The association only exists once the handshake finishes | SCTP is inside DTLS, so nothing is readable before the handshake completes |
| A peer that says nothing is dropped on its idle deadline | `peer_idle_ms` is enforced, which is what covers a browser closing its tab |
| Every datagram pushes the idle deadline back | a live but quiet peer is not dropped |
| A dialer keeps asking until a check is answered | the retransmit timer drives the client half, not a fixed count |

### tests/behaviour/grpc/

#### `config_test.zig`

| Test | What it verifies |
| :- | :- |
| `GrpcServerConfig` defaults | dispatch_model=ASYNC, kernel_backlog=1024, workers=0, max_streams=128, max_frame_size=16384, max_body=16384 |
| `GrpcClientConfig` basic fields | ip and port fields preserved |
| `GrpcStatus` enum values | OK=0, CANCELLED=1, UNIMPLEMENTED=12, UNAUTHENTICATED=16 |
| `GrpcContext.recvMessage` empty body | returns null immediately |
| `GrpcPrefix` roundtrip | writePrefix -> readPrefix preserves compress flag and message length |
| `parsePath` valid path | `/helloworld.Greeter/SayHello` -> `package_service="helloworld.Greeter"`, `method="SayHello"` |
| `parseTimeout` seconds | `"2S"` -> 2,000,000,000 nanoseconds |

---

## Edge Tests

Source: `tests/edge/`. Each file verifies boundary conditions and error paths.

### tests/edge/tcp/

Not wired in 0.6.x. These TCP cases now live in-file, see [Unit Tests: zix.Tcp (raw)](#zixtcp-raw).

### tests/edge/websocket/

#### `websocket_test.zig`

| Test | What it verifies |
| :- | :- |
| 0 bytes -> null | fewer than 2 bytes (can't read header) |
| 1 byte -> null | fewer than 2 bytes |
| Truncated payload -> null | header says 5 bytes but only 3 present |
| Extended 16-bit length (126-tier) | 130-byte payload: byte[1] carries 126 marker |
| `acceptKey` key too long -> `error.ZixKeyTooLong` | key >= 93 bytes exceeds 128-byte hash_input |

### tests/edge/udp/

Not wired in 0.6.x. These UDP cases now live in-file, see [Unit Tests: zix.Udp](#zixudp).

### tests/edge/uds/

Not wired in 0.6.x. These UDS cases now live in-file, see [Unit Tests: zix.Uds](#zixuds).

### tests/edge/logger/

#### `logger_test.zig`

| Test | What it verifies |
| :- | :- |
| `statusLevel` 2xx boundary | `access()` does not crash for every status class (100-599) |
| `Level` enum ordering | DEBUG < INFO < WARN < ERROR via `@intFromEnum` |
| `system()` below `save_min_level` is silent | calls below threshold do not open a file (`file_fd == -1`) |
| `access()` below `save_min_level` is silent | same: `file_fd == -1` after filtered call |
| `system()` with empty component does not panic | `component = ""` is safe |
| `system()` with empty format does not panic | `fmt = ""` is safe |
| `access()` with empty method and path does not panic | empty strings are safe |
| `init` with empty `save_path`, `file_fd` stays invalid | `file_fd == -1` with `save_path = ""` |
| Console OFF (no output or panic for any level) | all four levels produce no crash with `console = .OFF` |

### tests/edge/fix/

Not wired in 0.6.x. These FIX cases now live in-file, see [Unit Tests: zix.Fix](#zixfix).

### tests/edge/http1/

#### `body_test.zig`

Content-Length is what every dispatch model uses to decide whether a body is delivered whole, waited for, or drained, so a value the parser rejects changes which path a request takes.

| Test | What it verifies |
| :- | :- |
| absent Content-Length frames the request as bodyless | no header -> `content_length` 0, chunked flag false |
| zero Content-Length frames the request as bodyless | `Content-Length: 0` -> 0 |
| non-numeric Content-Length falls back to zero | `abc` -> 0 |
| Content-Length with a trailing space falls back to zero | `5 ` -> 0 |
| Content-Length past u64 falls back to zero | 23-digit value -> 0 |
| Content-Length is read case-insensitively | `cOnTeNt-LeNgTh` honored |
| chunked request sets the chunked flag beside Content-Length | both header values are kept |
| Expect 100-continue is flagged for a body-carrying request | `expect_continue` true |
| Request bodyReceived is zero for a bodyless request | and `body()` returns empty |
| Request bodyReceived tracks the delivered slice by default | 4-byte slice -> 4 |
| Request bodyComplete is true for a bodyless request | nothing declared, nothing could fall short |
| Request bodyComplete is independent of the delivered length | a short delivered slice stays complete, the engine override makes it false |

#### `core_test.zig`

| Test | What it verifies |
| :- | :- |
| `parseHead` missing CRLF terminator | returns `IncompleteHeader` |
| `parseHead` empty request line | returns `InvalidRequest` |
| `parseHead` missing HTTP version | returns `InvalidRequest` |
| `queryParam` key with empty value | returns an empty string, not null |
| `queryParam` absent key | returns null |
| `parseRange` start beyond total | returns null |
| `parseRange` missing `bytes=` prefix | returns null |
| `percentDecode` encoded space | decoded in place |

#### `static_cache_test.zig`

Every case here ends in a null hit, which the engines treat as "serve it uncached".

| Test | What it verifies |
| :- | :- |
| Declines a path that escapes public_dir | traversal, absolute, and empty are refused before any open |
| Declines a resolved path longer than its buffer | an oversize path is declined, not truncated |
| With ttl 0 never stores anything | the disabled default consumes no slot |
| Declines a directory | a directory opens but is not servable, so it is not published |
| Serves a zero-byte file as a real hit | `Content-Length: 0`, still a hit |
| Expiry is exact at the window boundary | fresh at `insert + ttl - 1`, expired at `insert + ttl` |
| Keeps serving after the table fills with pinned entries | a full table declines the new path and leaves held entries intact |
| Negotiation falls back to identity when a client rejects everything | serving the plain file beats refusing it |
| Init survives an absurd entry request | clamped against the descriptor budget, still a power of two |

#### `query_test.zig`

QUERY boundary conditions: the two peer-controlled values a QUERY puts on paths that bodyless methods never reached.

| Test | What it verifies |
| :- | :- |
| A lowercase method token is refused, not folded | RFC 9110 section 9.1, method names are case-sensitive |
| Http1 and Http answer a lowercase method the same way | one shared method table, so the two engines cannot drift apart again |
| A method token past the known maximum is refused, not truncated | bounded by the length switch |
| An unimplemented method answers 501, a broken line answers 400 | the two failures stay apart |
| A malformed request line is not reported as an unknown method | a line that never tokenized says nothing about the method |
| A QUERY with an empty method-adjacent target still parses | root target |
| Zero and absent Content-Length frame as bodyless | nothing declared means nothing to read |
| A chunked QUERY sets the chunked flag | chunked framing is method-agnostic |
| A QUERY may carry Expect 100-continue | the large-body handshake |
| A QUERY body past the receive buffer reports what arrived | `bodyReceived` vs `content_length`, the case a GET cannot express |
| A QUERY keeps both its query string and its content | the target parameters are not replaced by the body |
| The longest query content type is matched, not truncated | 33 bytes, the value that overran the old buffer |
| An absurd Content-Type reports no match instead of overrunning | a peer controls this header |
| An empty Content-Type value reports no match | empty, lone semicolon, whitespace |
| A multipart QUERY boundary parameter does not defeat the match | parameters are stripped first |
| A QUERY store is refused even when the response fits the cache | not a size effect |
| A QUERY encoded store is refused on the compressed path too | the per-encoding slots carry the same refusal |

### tests/edge/http2/

#### `server_test.zig`

Port: 18100.

| Test | What it verifies |
| :- | :- |
| bad PRI preface causes server to close connection | malformed preface bytes -> server closes the connection cleanly |
| client sends GOAWAY and server connection loop exits | GOAWAY frame -> server exits the frame loop without error |
| `Http2Server.init` rejects port zero | returns `error.ZixPortNotConfigured` |
| `HpackDecoder` decode of empty block returns zero headers | `decode(&.{}, ...)` returns 0 headers without error |
| `writeFrameHeader` stream_id high bit is cleared on read | `stream_id = 0x7FFF_FFFF` roundtrips correctly via pipe |

### tests/edge/http3/

Not wired in 0.6.x. These HTTP/3 cases now live in-file, see [Unit Tests: zix.Http3](#zixhttp3).

### tests/edge/webrtc/

#### `session_test.zig`

Everything arrives on one port and is sorted by its first byte, so the boundaries here are about
what a peer does with a datagram it cannot use.

| Test | What it verifies |
| :- | :- |
| A peer survives every first byte there is | all 256 values are classified and none of them panics |
| An empty datagram is dropped and changes nothing | no state moves on a zero-length receive |
| A DTLS record whose length runs off the end is not read past | the declared length is never trusted over the buffer |
| A STUN message with the right first byte and nothing else is refused | routing is not validation, the magic cookie still has to check out |
| Application data before the handshake finishes goes nowhere | epoch 1 records are refused until there are epoch 1 keys |
| The same garbage a thousand times still leaves the peer alive | a repeated bad datagram exhausts nothing |
| A dialer refuses a response carrying somebody else's transaction | the transaction id is checked, not just the message type |

### tests/edge/grpc/

#### `server_test.zig`

Ports: 18220-18221.

| Test | What it verifies |
| :- | :- |
| `readGrpcPrefix` with 4 bytes | returns `error.ZixHttp2_GrpcPrefix_TooShort` |
| `readGrpcPrefix` with empty slice | returns `error.ZixHttp2_GrpcPrefix_TooShort` |
| `GrpcContext.recvMessage` body shorter than prefix | body has 3 bytes (need 5 for prefix): returns null |
| `GrpcContext.recvMessage` msg_len exceeds body | prefix claims 100 bytes but body has only 5: returns null |
| `parsePath` empty string | returns null |
| `parsePath` no leading slash | returns null |
| `parsePath` only slash | returns null |
| `detectContentType` no header | returns UNKNOWN |
| `detectContentType` text/plain | returns UNKNOWN |
| `parseTimeout` single character | returns null |
| `GrpcClient.connect` port zero | returns `error.ZixPortNotConfigured` |
| `serveConn` closes cleanly on immediate client disconnect | server accepts, client disconnects immediately, no crash or error |
| gRPC finish-only handler delivers error status to client | handler calls `res.finish(INVALID_ARGUMENT, ...)` only, client receives the error status without any data frames |

---

###### end of tests
