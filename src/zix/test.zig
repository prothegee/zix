//! ZIX unit and edge test
//!
//! ### file: src/zix/test.zig
//! 
//! ### author: Prana Ron
//! 
//! ---------------------------------------------------------
//! 
//! ### brief:
//! 
//! ZIX unit and edge test entry: imports every source file so its tests run.
//! 
//! ### note:
//! 
//! A test root only collects tests from itself and files it imports by path.
//! Tests inside an imported module are skipped, so every file is imported here.
//! One group per directory, sorted by path. Linux only files come last.
//! 
//! ---------------------------------------------------------
//! 
//! ### licenses:
//! 
//! - BSD-3-Clause
//! 
//! ### copyright:
//! 
//! - (c) Prana Ron // @prothegee // prothegee@pm.me
//! 
//! ### contributors:
//! 
//! - Prana Ron // @prothegee // prothegee@pm.me
//!

const builtin = @import("builtin");

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test {
    _ = @import("lib.zig");

    _ = @import("channel/Channel.zig");

    _ = @import("logger/Config.zig");
    _ = @import("logger/FileSink.zig");
    _ = @import("logger/Flusher.zig");
    _ = @import("logger/Logger.zig");
    _ = @import("logger/Sink.zig");
    _ = @import("logger/Timestamp.zig");
    _ = @import("logger/console_mode.zig");
    _ = @import("logger/dir.zig");
    _ = @import("logger/format.zig");
    _ = @import("logger/windows_file.zig");

    _ = @import("multiplexers/AcceptPause.zig");
    _ = @import("multiplexers/ConnPark.zig");
    _ = @import("multiplexers/cpu_affinity.zig");
    _ = @import("multiplexers/reuseport.zig");
    _ = @import("multiplexers/slab.zig");

    _ = @import("multiplexers/tls_conn/conn_table.zig");

    _ = @import("shared/dispatch.zig");

    _ = @import("tcp/Config.zig");
    _ = @import("tcp/ConnArgs.zig");
    _ = @import("tcp/RespSink.zig");
    _ = @import("tcp/Server.zig");
    _ = @import("tcp/Tcp.zig");
    _ = @import("tcp/args.zig");
    _ = @import("tcp/connection.zig");
    _ = @import("tcp/frame.zig");
    _ = @import("tcp/handler.zig");
    _ = @import("tcp/log.zig");

    _ = @import("tcp/dispatch/async.zig");

    _ = @import("tcp/fix/Answer.zig");
    _ = @import("tcp/fix/BuildField.zig");
    _ = @import("tcp/fix/Config.zig");
    _ = @import("tcp/fix/ConnArgs.zig");
    _ = @import("tcp/fix/Context.zig");
    _ = @import("tcp/fix/Field.zig");
    _ = @import("tcp/fix/Fix.zig");
    _ = @import("tcp/fix/Request.zig");
    _ = @import("tcp/fix/RespSink.zig");
    _ = @import("tcp/fix/Response.zig");
    _ = @import("tcp/fix/RingResult.zig");
    _ = @import("tcp/fix/ServeOpts.zig");
    _ = @import("tcp/fix/Server.zig");
    _ = @import("tcp/fix/Session.zig");
    _ = @import("tcp/fix/admin.zig");
    _ = @import("tcp/fix/builder.zig");
    _ = @import("tcp/fix/checksum.zig");
    _ = @import("tcp/fix/clock.zig");
    _ = @import("tcp/fix/connection.zig");
    _ = @import("tcp/fix/handler.zig");
    _ = @import("tcp/fix/log.zig");
    _ = @import("tcp/fix/msg_type.zig");
    _ = @import("tcp/fix/parser.zig");
    _ = @import("tcp/fix/router.zig");
    _ = @import("tcp/fix/serve.zig");
    _ = @import("tcp/fix/tag.zig");
    _ = @import("tcp/fix/wire.zig");
    _ = @import("tcp/fix/writer.zig");

    _ = @import("tcp/fix/dispatch/async.zig");

    _ = @import("tcp/http1/BodyInfo.zig");
    _ = @import("tcp/http1/ChunkedFrame.zig");
    _ = @import("tcp/http1/ChunkedRead.zig");
    _ = @import("tcp/http1/Config.zig");
    _ = @import("tcp/http1/ConnArgs.zig");
    _ = @import("tcp/http1/ConnEntry.zig");
    _ = @import("tcp/http1/ConnRegistry.zig");
    _ = @import("tcp/http1/Context.zig");
    _ = @import("tcp/http1/HeaderSpan.zig");
    _ = @import("tcp/http1/Http1.zig");
    _ = @import("tcp/http1/HttpHeader.zig");
    _ = @import("tcp/http1/ParseResult.zig");
    _ = @import("tcp/http1/ParsedHead.zig");
    _ = @import("tcp/http1/PathParam.zig");
    _ = @import("tcp/http1/Request.zig");
    _ = @import("tcp/http1/RespSink.zig");
    _ = @import("tcp/http1/Response.zig");
    _ = @import("tcp/http1/ServeOpts.zig");
    _ = @import("tcp/http1/Server.zig");
    _ = @import("tcp/http1/SseWriter.zig");
    _ = @import("tcp/http1/TlsPeerSlot.zig");
    _ = @import("tcp/http1/TlsPeers.zig");
    _ = @import("tcp/http1/TlsStreamSink.zig");
    _ = @import("tcp/http1/cache.zig");
    _ = @import("tcp/http1/chunk.zig");
    _ = @import("tcp/http1/compress.zig");
    _ = @import("tcp/http1/connection.zig");
    _ = @import("tcp/http1/date.zig");
    _ = @import("tcp/http1/handler.zig");
    _ = @import("tcp/http1/head.zig");
    _ = @import("tcp/http1/header.zig");
    _ = @import("tcp/http1/log.zig");
    _ = @import("tcp/http1/parser.zig");
    _ = @import("tcp/http1/reader.zig");
    _ = @import("tcp/http1/router.zig");
    _ = @import("tcp/http1/serve.zig");
    _ = @import("tcp/http1/served.zig");
    _ = @import("tcp/http1/static.zig");
    _ = @import("tcp/http1/tls_feed.zig");
    _ = @import("tcp/http1/tls_serve.zig");
    _ = @import("tcp/http1/websocket.zig");
    _ = @import("tcp/http1/writer.zig");

    _ = @import("tcp/http1/dispatch/async.zig");

    _ = @import("tcp/http1/tls_feed/Serve.zig");
    _ = @import("tcp/http1/tls_feed/State.zig");
    _ = @import("tcp/http1/tls_feed/step.zig");

    _ = @import("tcp/http1/tls_serve/HandlerResult.zig");

    _ = @import("tcp/http1/websocket/WebSocketPending.zig");
    _ = @import("tcp/http1/websocket/WsFrame.zig");
    _ = @import("tcp/http1/websocket/WsParseResult.zig");
    _ = @import("tcp/http1/websocket/WsPumpResult.zig");
    _ = @import("tcp/http1/websocket/WsRingPumpResult.zig");
    _ = @import("tcp/http1/websocket/WsSendSink.zig");
    _ = @import("tcp/http1/websocket/frame.zig");
    _ = @import("tcp/http1/websocket/frame_fn.zig");
    _ = @import("tcp/http1/websocket/opcode.zig");
    _ = @import("tcp/http1/websocket/pending.zig");
    _ = @import("tcp/http1/websocket/pump.zig");
    _ = @import("tcp/http1/websocket/send.zig");
    _ = @import("tcp/http1/websocket/upgrade.zig");

    _ = @import("tcp/http2/CoalesceSink.zig");
    _ = @import("tcp/http2/Config.zig");
    _ = @import("tcp/http2/ConnEntry.zig");
    _ = @import("tcp/http2/ConnRegistry.zig");
    _ = @import("tcp/http2/Context.zig");
    _ = @import("tcp/http2/FrameHeader.zig");
    _ = @import("tcp/http2/Http2.zig");
    _ = @import("tcp/http2/Request.zig");
    _ = @import("tcp/http2/Response.zig");
    _ = @import("tcp/http2/ServeOpts.zig");
    _ = @import("tcp/http2/Server.zig");
    _ = @import("tcp/http2/Stream.zig");
    _ = @import("tcp/http2/UpgradeHead.zig");
    _ = @import("tcp/http2/cache.zig");
    _ = @import("tcp/http2/coalesce.zig");
    _ = @import("tcp/http2/control.zig");
    _ = @import("tcp/http2/declared.zig");
    _ = @import("tcp/http2/frame.zig");
    _ = @import("tcp/http2/frame_payload.zig");
    _ = @import("tcp/http2/handler.zig");
    _ = @import("tcp/http2/log.zig");
    _ = @import("tcp/http2/peer_settings.zig");
    _ = @import("tcp/http2/reader.zig");
    _ = @import("tcp/http2/router.zig");
    _ = @import("tcp/http2/send_best_effort.zig");
    _ = @import("tcp/http2/serve.zig");
    _ = @import("tcp/http2/static.zig");
    _ = @import("tcp/http2/stream_body.zig");
    _ = @import("tcp/http2/stream_invoke.zig");
    _ = @import("tcp/http2/stream_slot.zig");
    _ = @import("tcp/http2/stream_state.zig");
    _ = @import("tcp/http2/upgrade.zig");
    _ = @import("tcp/http2/writer.zig");

    _ = @import("tcp/http2/dispatch/async.zig");
    _ = @import("tcp/http2/dispatch/epoll.zig");
    _ = @import("tcp/http2/dispatch/uring.zig");

    _ = @import("tcp/http2/grpc/Config.zig");
    _ = @import("tcp/http2/grpc/ConnEntry.zig");
    _ = @import("tcp/http2/grpc/ConnMutex.zig");
    _ = @import("tcp/http2/grpc/ConnReader.zig");
    _ = @import("tcp/http2/grpc/ConnRegistry.zig");
    _ = @import("tcp/http2/grpc/Context.zig");
    _ = @import("tcp/http2/grpc/DispatchTask.zig");
    _ = @import("tcp/http2/grpc/Grpc.zig");
    _ = @import("tcp/http2/grpc/GrpcPath.zig");
    _ = @import("tcp/http2/grpc/ReplyStage.zig");
    _ = @import("tcp/http2/grpc/Request.zig");
    _ = @import("tcp/http2/grpc/Response.zig");
    _ = @import("tcp/http2/grpc/ServeOpts.zig");
    _ = @import("tcp/http2/grpc/Stream.zig");
    _ = @import("tcp/http2/grpc/cache.zig");
    _ = @import("tcp/http2/grpc/content_type.zig");
    _ = @import("tcp/http2/grpc/deadline.zig");
    _ = @import("tcp/http2/grpc/encoding.zig");
    _ = @import("tcp/http2/grpc/handler.zig");
    _ = @import("tcp/http2/grpc/log.zig");
    _ = @import("tcp/http2/grpc/path.zig");
    _ = @import("tcp/http2/grpc/router.zig");
    _ = @import("tcp/http2/grpc/serve.zig");
    _ = @import("tcp/http2/grpc/server.zig");
    _ = @import("tcp/http2/grpc/status.zig");
    _ = @import("tcp/http2/grpc/stream_dispatch.zig");
    _ = @import("tcp/http2/grpc/stream_slot.zig");
    _ = @import("tcp/http2/grpc/timeout.zig");
    _ = @import("tcp/http2/grpc/window.zig");

    _ = @import("tcp/http2/grpc/dispatch/async.zig");
    _ = @import("tcp/http2/grpc/dispatch/epoll.zig");
    _ = @import("tcp/http2/grpc/dispatch/uring.zig");

    _ = @import("tcp/http2/grpc/frame/GrpcPrefix.zig");
    _ = @import("tcp/http2/grpc/frame/builder.zig");
    _ = @import("tcp/http2/grpc/frame/gzip.zig");
    _ = @import("tcp/http2/grpc/frame/prefix.zig");
    _ = @import("tcp/http2/grpc/frame/reply_block.zig");
    _ = @import("tcp/http2/grpc/frame/send.zig");

    _ = @import("tcp/http2/grpc/mux/MuxConn.zig");
    _ = @import("tcp/http2/grpc/mux/frame_loop.zig");
    _ = @import("tcp/http2/grpc/mux/mux_dispatch.zig");
    _ = @import("tcp/http2/grpc/mux/mux_upgrade.zig");
    _ = @import("tcp/http2/grpc/mux/process.zig");
    _ = @import("tcp/http2/grpc/mux/settings_frame.zig");
    _ = @import("tcp/http2/grpc/mux/stage_frame.zig");
    _ = @import("tcp/http2/grpc/mux/stream_pool.zig");
    _ = @import("tcp/http2/grpc/mux/tcp_cork.zig");

    _ = @import("tcp/http2/grpc/proto/MessageReader.zig");
    _ = @import("tcp/http2/grpc/proto/ProtoField.zig");
    _ = @import("tcp/http2/grpc/proto/field.zig");
    _ = @import("tcp/http2/grpc/proto/varint.zig");
    _ = @import("tcp/http2/grpc/proto/wire_type.zig");

    _ = @import("tcp/http2/hpack/DynamicTable.zig");
    _ = @import("tcp/http2/hpack/Header.zig");
    _ = @import("tcp/http2/hpack/HpackDecoder.zig");
    _ = @import("tcp/http2/hpack/HpackEncoder.zig");
    _ = @import("tcp/http2/hpack/HuffSym.zig");
    _ = @import("tcp/http2/hpack/RespPrefix.zig");
    _ = @import("tcp/http2/hpack/huffman.zig");
    _ = @import("tcp/http2/hpack/huffman_table.zig");
    _ = @import("tcp/http2/hpack/integer.zig");
    _ = @import("tcp/http2/hpack/response_block.zig");
    _ = @import("tcp/http2/hpack/static_table.zig");

    _ = @import("tcp/http2/mux/MuxConn.zig");
    _ = @import("tcp/http2/mux/MuxStream.zig");
    _ = @import("tcp/http2/mux/conn_outcome.zig");
    _ = @import("tcp/http2/mux/flow.zig");
    _ = @import("tcp/http2/mux/frame_loop.zig");
    _ = @import("tcp/http2/mux/mux_dispatch.zig");
    _ = @import("tcp/http2/mux/mux_phase.zig");
    _ = @import("tcp/http2/mux/mux_upgrade.zig");
    _ = @import("tcp/http2/mux/process.zig");
    _ = @import("tcp/http2/mux/send_stream.zig");
    _ = @import("tcp/http2/mux/stream_pool.zig");

    _ = @import("tls/tls_session.zig");

    _ = @import("tls/tls_session/FeedResult.zig");
    _ = @import("tls/tls_session/Session.zig");
    _ = @import("tls/tls_session/outcome.zig");
    _ = @import("tls/tls_session/phase.zig");
    _ = @import("tls/tls_session/track.zig");

    _ = @import("udp/ClientRecord.zig");
    _ = @import("udp/Config.zig");
    _ = @import("udp/Sink.zig");
    _ = @import("udp/Udp.zig");
    _ = @import("udp/args.zig");
    _ = @import("udp/endianness.zig");
    _ = @import("udp/feedback.zig");
    _ = @import("udp/handler.zig");
    _ = @import("udp/log.zig");
    _ = @import("udp/packet.zig");
    _ = @import("udp/raw.zig");
    _ = @import("udp/serve.zig");
    _ = @import("udp/server.zig");

    _ = @import("udp/datagram/Datagram.zig");
    _ = @import("udp/datagram/PortableSink.zig");
    _ = @import("udp/datagram/RecvBatch.zig");
    _ = @import("udp/datagram/SendBatch.zig");
    _ = @import("udp/datagram/address.zig");
    _ = @import("udp/datagram/gso.zig");
    _ = @import("udp/datagram/socket.zig");

    _ = @import("udp/dispatch/WorkerCtx.zig");
    _ = @import("udp/dispatch/async.zig");

    _ = @import("udp/http3/Config.zig");
    _ = @import("udp/http3/Context.zig");
    _ = @import("udp/http3/Http3.zig");
    _ = @import("udp/http3/PathParam.zig");
    _ = @import("udp/http3/Request.zig");
    _ = @import("udp/http3/Response.zig");
    _ = @import("udp/http3/Server.zig");
    _ = @import("udp/http3/clock.zig");
    _ = @import("udp/http3/content_encoding.zig");
    _ = @import("udp/http3/handler.zig");
    _ = @import("udp/http3/log.zig");
    _ = @import("udp/http3/router.zig");
    _ = @import("udp/http3/static.zig");

    _ = @import("udp/http3/dispatch/WorkerCtx.zig");
    _ = @import("udp/http3/dispatch/WorkerState.zig");
    _ = @import("udp/http3/dispatch/async.zig");

    _ = @import("udp/http3/h3/ControlStream.zig");
    _ = @import("udp/http3/h3/DecodedRequest.zig");
    _ = @import("udp/http3/h3/Field.zig");
    _ = @import("udp/http3/h3/FrameWalk.zig");
    _ = @import("udp/http3/h3/Framing.zig");
    _ = @import("udp/http3/h3/GoawayTracker.zig");
    _ = @import("udp/http3/h3/MaxPushIdTracker.zig");
    _ = @import("udp/http3/h3/ParsedStream.zig");
    _ = @import("udp/http3/h3/StreamFrame.zig");
    _ = @import("udp/http3/h3/StreamPiece.zig");
    _ = @import("udp/http3/h3/StreamRequest.zig");
    _ = @import("udp/http3/h3/frame_type.zig");
    _ = @import("udp/http3/h3/h3.zig");
    _ = @import("udp/http3/h3/http3_error.zig");
    _ = @import("udp/http3/h3/message_kind.zig");
    _ = @import("udp/http3/h3/request.zig");
    _ = @import("udp/http3/h3/request_state.zig");
    _ = @import("udp/http3/h3/response.zig");
    _ = @import("udp/http3/h3/role.zig");

    _ = @import("udp/http3/h3/qpack/DynEntry.zig");
    _ = @import("udp/http3/h3/qpack/DynamicTable.zig");
    _ = @import("udp/http3/h3/qpack/Field.zig");
    _ = @import("udp/http3/h3/qpack/IndexedFieldLine.zig");
    _ = @import("udp/http3/h3/qpack/IntResult.zig");
    _ = @import("udp/http3/h3/qpack/LiteralNameRef.zig");
    _ = @import("udp/http3/h3/qpack/StreamRegistry.zig");
    _ = @import("udp/http3/h3/qpack/decoder_instruction.zig");
    _ = @import("udp/http3/h3/qpack/huffman.zig");
    _ = @import("udp/http3/h3/qpack/qpack.zig");
    _ = @import("udp/http3/h3/qpack/qpack_dynamic.zig");
    _ = @import("udp/http3/h3/qpack/qpack_error.zig");

    _ = @import("udp/http3/h3/reassembly/PendingStream.zig");
    _ = @import("udp/http3/h3/reassembly/Pool.zig");
    _ = @import("udp/http3/h3/reassembly/feed.zig");
    _ = @import("udp/http3/h3/reassembly/reassembly.zig");

    _ = @import("udp/http3/quic/Ack.zig");
    _ = @import("udp/http3/quic/AckRange.zig");
    _ = @import("udp/http3/quic/AckTracker.zig");
    _ = @import("udp/http3/quic/AesKeys.zig");
    _ = @import("udp/http3/quic/AntiAmplification.zig");
    _ = @import("udp/http3/quic/AppKeys.zig");
    _ = @import("udp/http3/quic/ChaChaKeys.zig");
    _ = @import("udp/http3/quic/CongestionController.zig");
    _ = @import("udp/http3/quic/ConnClose.zig");
    _ = @import("udp/http3/quic/ConnId.zig");
    _ = @import("udp/http3/quic/ConnIdPool.zig");
    _ = @import("udp/http3/quic/Connection.zig");
    _ = @import("udp/http3/quic/CryptoStream.zig");
    _ = @import("udp/http3/quic/FlightPacket.zig");
    _ = @import("udp/http3/quic/FlowLimit.zig");
    _ = @import("udp/http3/quic/HandshakeFlight.zig");
    _ = @import("udp/http3/quic/HandshakeKeys.zig");
    _ = @import("udp/http3/quic/InitialKeys.zig");
    _ = @import("udp/http3/quic/InitialSecrets.zig");
    _ = @import("udp/http3/quic/KeyUsage.zig");
    _ = @import("udp/http3/quic/LongHeader.zig");
    _ = @import("udp/http3/quic/Maintenance.zig");
    _ = @import("udp/http3/quic/NewConnId.zig");
    _ = @import("udp/http3/quic/Opened.zig");
    _ = @import("udp/http3/quic/ParsedFrame.zig");
    _ = @import("udp/http3/quic/ReplyPool.zig");
    _ = @import("udp/http3/quic/RetryKeyNonce.zig");
    _ = @import("udp/http3/quic/RttEstimator.zig");
    _ = @import("udp/http3/quic/SendStream.zig");
    _ = @import("udp/http3/quic/SentRange.zig");
    _ = @import("udp/http3/quic/SentRangeInfo.zig");
    _ = @import("udp/http3/quic/ServerHello.zig");
    _ = @import("udp/http3/quic/ServerInitial.zig");
    _ = @import("udp/http3/quic/ShortHeader.zig");
    _ = @import("udp/http3/quic/TransportParams.zig");
    _ = @import("udp/http3/quic/Varint.zig");
    _ = @import("udp/http3/quic/ZeroRttPolicy.zig");
    _ = @import("udp/http3/quic/aead_id.zig");
    _ = @import("udp/http3/quic/close.zig");
    _ = @import("udp/http3/quic/close_event.zig");
    _ = @import("udp/http3/quic/close_state.zig");
    _ = @import("udp/http3/quic/crypto.zig");
    _ = @import("udp/http3/quic/demux.zig");
    _ = @import("udp/http3/quic/endpoint.zig");
    _ = @import("udp/http3/quic/flight.zig");
    _ = @import("udp/http3/quic/flow.zig");
    _ = @import("udp/http3/quic/frame.zig");
    _ = @import("udp/http3/quic/frame_kind.zig");
    _ = @import("udp/http3/quic/key_action.zig");
    _ = @import("udp/http3/quic/keyschedule.zig");
    _ = @import("udp/http3/quic/packet.zig");
    _ = @import("udp/http3/quic/protection.zig");
    _ = @import("udp/http3/quic/quic_tls.zig");
    _ = @import("udp/http3/quic/recovery.zig");
    _ = @import("udp/http3/quic/recv_event.zig");
    _ = @import("udp/http3/quic/recv_state.zig");
    _ = @import("udp/http3/quic/send_event.zig");
    _ = @import("udp/http3/quic/send_state.zig");
    _ = @import("udp/http3/quic/serverhello.zig");
    _ = @import("udp/http3/quic/space.zig");
    _ = @import("udp/http3/quic/stream.zig");
    _ = @import("udp/http3/quic/stream_type.zig");
    _ = @import("udp/http3/quic/transport_params.zig");
    _ = @import("udp/http3/quic/varint.zig");

    _ = @import("udp/http3/serve/event.zig");
    _ = @import("udp/http3/serve/handshake.zig");
    _ = @import("udp/http3/serve/maintenance.zig");
    _ = @import("udp/http3/serve/pump.zig");
    _ = @import("udp/http3/serve/ready.zig");
    _ = @import("udp/http3/serve/respond.zig");
    _ = @import("udp/http3/serve/serve.zig");

    _ = @import("udp/webrtc/Context.zig");
    _ = @import("udp/webrtc/Message.zig");
    _ = @import("udp/webrtc/ServerConfig.zig");
    _ = @import("udp/webrtc/Webrtc.zig");
    _ = @import("udp/webrtc/clock.zig");
    _ = @import("udp/webrtc/connection.zig");
    _ = @import("udp/webrtc/demux.zig");
    _ = @import("udp/webrtc/dtls_session.zig");
    _ = @import("udp/webrtc/event.zig");
    _ = @import("udp/webrtc/fanout.zig");
    _ = @import("udp/webrtc/handler.zig");
    _ = @import("udp/webrtc/log.zig");
    _ = @import("udp/webrtc/server.zig");
    _ = @import("udp/webrtc/table.zig");
    _ = @import("udp/webrtc/timer.zig");

    _ = @import("udp/webrtc/connection/Connection.zig");
    _ = @import("udp/webrtc/connection/Options.zig");
    _ = @import("udp/webrtc/connection/Outcome.zig");
    _ = @import("udp/webrtc/connection/Secrets.zig");

    _ = @import("udp/webrtc/datachannel/channel.zig");
    _ = @import("udp/webrtc/datachannel/dcep.zig");
    _ = @import("udp/webrtc/datachannel/payload.zig");
    _ = @import("udp/webrtc/datachannel/peer.zig");
    _ = @import("udp/webrtc/datachannel/registry.zig");
    _ = @import("udp/webrtc/datachannel/reset.zig");
    _ = @import("udp/webrtc/datachannel/stream_id.zig");

    _ = @import("udp/webrtc/datachannel/channel/Channel.zig");
    _ = @import("udp/webrtc/datachannel/channel/Fields.zig");
    _ = @import("udp/webrtc/datachannel/channel/Options.zig");
    _ = @import("udp/webrtc/datachannel/channel/state.zig");

    _ = @import("udp/webrtc/datachannel/dcep/Open.zig");
    _ = @import("udp/webrtc/datachannel/dcep/channel_type.zig");
    _ = @import("udp/webrtc/datachannel/dcep/message_type.zig");
    _ = @import("udp/webrtc/datachannel/dcep/priority.zig");

    _ = @import("udp/webrtc/datachannel/payload/Message.zig");
    _ = @import("udp/webrtc/datachannel/payload/identifier.zig");
    _ = @import("udp/webrtc/datachannel/payload/kind.zig");

    _ = @import("udp/webrtc/datachannel/peer/Config.zig");
    _ = @import("udp/webrtc/datachannel/peer/Incoming.zig");
    _ = @import("udp/webrtc/datachannel/peer/OpenRequest.zig");
    _ = @import("udp/webrtc/datachannel/peer/Peer.zig");

    _ = @import("udp/webrtc/datachannel/registry/Limits.zig");
    _ = @import("udp/webrtc/datachannel/registry/Registry.zig");

    _ = @import("udp/webrtc/datachannel/reset/Answered.zig");
    _ = @import("udp/webrtc/datachannel/reset/Completed.zig");
    _ = @import("udp/webrtc/datachannel/reset/Deferred.zig");
    _ = @import("udp/webrtc/datachannel/reset/Driver.zig");
    _ = @import("udp/webrtc/datachannel/reset/Handled.zig");
    _ = @import("udp/webrtc/datachannel/reset/Release.zig");

    _ = @import("udp/webrtc/dispatch/TestPeer.zig");
    _ = @import("udp/webrtc/dispatch/Worker.zig");
    _ = @import("udp/webrtc/dispatch/WorkerCtx.zig");
    _ = @import("udp/webrtc/dispatch/async.zig");
    _ = @import("udp/webrtc/dispatch/bind.zig");
    _ = @import("udp/webrtc/dispatch/options.zig");
    _ = @import("udp/webrtc/dispatch/secrets.zig");
    _ = @import("udp/webrtc/dispatch/test_support.zig");

    _ = @import("udp/webrtc/dtls_session/Options.zig");
    _ = @import("udp/webrtc/dtls_session/Outcome.zig");
    _ = @import("udp/webrtc/dtls_session/Session.zig");
    _ = @import("udp/webrtc/dtls_session/state.zig");

    _ = @import("udp/webrtc/fanout/Sink.zig");

    _ = @import("udp/webrtc/ice/candidate.zig");
    _ = @import("udp/webrtc/ice/check.zig");
    _ = @import("udp/webrtc/ice/credentials.zig");
    _ = @import("udp/webrtc/ice/lite.zig");

    _ = @import("udp/webrtc/ice/candidate/Candidate.zig");
    _ = @import("udp/webrtc/ice/candidate/component.zig");
    _ = @import("udp/webrtc/ice/candidate/transport.zig");
    _ = @import("udp/webrtc/ice/candidate/type.zig");

    _ = @import("udp/webrtc/ice/check/Check.zig");
    _ = @import("udp/webrtc/ice/check/Request.zig");
    _ = @import("udp/webrtc/ice/check/role.zig");

    _ = @import("udp/webrtc/ice/credentials/Credentials.zig");
    _ = @import("udp/webrtc/ice/credentials/Username.zig");

    _ = @import("udp/webrtc/ice/lite/Outcome.zig");
    _ = @import("udp/webrtc/ice/lite/Responder.zig");

    _ = @import("udp/webrtc/media/feedback.zig");
    _ = @import("udp/webrtc/media/forward.zig");
    _ = @import("udp/webrtc/media/mux.zig");
    _ = @import("udp/webrtc/media/peer_media.zig");
    _ = @import("udp/webrtc/media/profile.zig");
    _ = @import("udp/webrtc/media/report.zig");
    _ = @import("udp/webrtc/media/route.zig");
    _ = @import("udp/webrtc/media/rtcp.zig");
    _ = @import("udp/webrtc/media/rtp.zig");
    _ = @import("udp/webrtc/media/srtcp.zig");
    _ = @import("udp/webrtc/media/srtp.zig");
    _ = @import("udp/webrtc/media/srtp_auth.zig");
    _ = @import("udp/webrtc/media/srtp_cipher.zig");
    _ = @import("udp/webrtc/media/srtp_index.zig");
    _ = @import("udp/webrtc/media/srtp_key.zig");
    _ = @import("udp/webrtc/media/stream_set.zig");

    _ = @import("udp/webrtc/media/feedback/Entries.zig");
    _ = @import("udp/webrtc/media/feedback/Feedback.zig");
    _ = @import("udp/webrtc/media/feedback/Lost.zig");
    _ = @import("udp/webrtc/media/feedback/Nack.zig");
    _ = @import("udp/webrtc/media/feedback/payload_format.zig");
    _ = @import("udp/webrtc/media/feedback/transport_format.zig");

    _ = @import("udp/webrtc/media/forward/Mapping.zig");

    _ = @import("udp/webrtc/media/peer_media/Opened.zig");
    _ = @import("udp/webrtc/media/peer_media/PeerMedia.zig");

    _ = @import("udp/webrtc/media/profile/Parameters.zig");

    _ = @import("udp/webrtc/media/report/Blocks.zig");
    _ = @import("udp/webrtc/media/report/NtpTimestamp.zig");
    _ = @import("udp/webrtc/media/report/ReceiverReport.zig");
    _ = @import("udp/webrtc/media/report/ReportBlock.zig");
    _ = @import("udp/webrtc/media/report/SenderInfo.zig");
    _ = @import("udp/webrtc/media/report/SenderReport.zig");

    _ = @import("udp/webrtc/media/route/Route.zig");
    _ = @import("udp/webrtc/media/route/Table.zig");

    _ = @import("udp/webrtc/media/rtcp/Iterator.zig");
    _ = @import("udp/webrtc/media/rtcp/Packet.zig");
    _ = @import("udp/webrtc/media/rtcp/packet_type.zig");

    _ = @import("udp/webrtc/media/rtp/Fields.zig");
    _ = @import("udp/webrtc/media/rtp/Header.zig");
    _ = @import("udp/webrtc/media/rtp/Packet.zig");

    _ = @import("udp/webrtc/media/srtcp/Session.zig");

    _ = @import("udp/webrtc/media/srtp/Session.zig");

    _ = @import("udp/webrtc/media/srtp_index/Estimator.zig");
    _ = @import("udp/webrtc/media/srtp_index/Index.zig");
    _ = @import("udp/webrtc/media/srtp_index/ReplayList.zig");

    _ = @import("udp/webrtc/media/srtp_key/SessionKeys.zig");
    _ = @import("udp/webrtc/media/srtp_key/label.zig");

    _ = @import("udp/webrtc/media/stream_set/Entry.zig");
    _ = @import("udp/webrtc/media/stream_set/StreamSet.zig");

    _ = @import("udp/webrtc/sctp/association.zig");
    _ = @import("udp/webrtc/sctp/checksum.zig");
    _ = @import("udp/webrtc/sctp/chunk.zig");
    _ = @import("udp/webrtc/sctp/congestion.zig");
    _ = @import("udp/webrtc/sctp/cookie.zig");
    _ = @import("udp/webrtc/sctp/data.zig");
    _ = @import("udp/webrtc/sctp/error_cause.zig");
    _ = @import("udp/webrtc/sctp/forward_tsn.zig");
    _ = @import("udp/webrtc/sctp/heartbeat.zig");
    _ = @import("udp/webrtc/sctp/init.zig");
    _ = @import("udp/webrtc/sctp/packet.zig");
    _ = @import("udp/webrtc/sctp/parameter.zig");
    _ = @import("udp/webrtc/sctp/reassembly.zig");
    _ = @import("udp/webrtc/sctp/receive_queue.zig");
    _ = @import("udp/webrtc/sctp/reconfig.zig");
    _ = @import("udp/webrtc/sctp/rto.zig");
    _ = @import("udp/webrtc/sctp/sack.zig");
    _ = @import("udp/webrtc/sctp/send_queue.zig");
    _ = @import("udp/webrtc/sctp/serial.zig");
    _ = @import("udp/webrtc/sctp/teardown.zig");

    _ = @import("udp/webrtc/sctp/association/Association.zig");
    _ = @import("udp/webrtc/sctp/association/Config.zig");
    _ = @import("udp/webrtc/sctp/association/Identity.zig");
    _ = @import("udp/webrtc/sctp/association/Outcome.zig");
    _ = @import("udp/webrtc/sctp/association/SendOptions.zig");
    _ = @import("udp/webrtc/sctp/association/state.zig");

    _ = @import("udp/webrtc/sctp/chunk/Chunk.zig");
    _ = @import("udp/webrtc/sctp/chunk/Iterator.zig");
    _ = @import("udp/webrtc/sctp/chunk/type.zig");
    _ = @import("udp/webrtc/sctp/chunk/unknown_action.zig");

    _ = @import("udp/webrtc/sctp/congestion/Config.zig");
    _ = @import("udp/webrtc/sctp/congestion/Window.zig");
    _ = @import("udp/webrtc/sctp/congestion/phase.zig");

    _ = @import("udp/webrtc/sctp/cookie/Contents.zig");
    _ = @import("udp/webrtc/sctp/cookie/Signer.zig");

    _ = @import("udp/webrtc/sctp/data/Data.zig");

    _ = @import("udp/webrtc/sctp/error_cause/Cause.zig");
    _ = @import("udp/webrtc/sctp/error_cause/Iterator.zig");
    _ = @import("udp/webrtc/sctp/error_cause/code.zig");

    _ = @import("udp/webrtc/sctp/forward_tsn/ForwardTsn.zig");
    _ = @import("udp/webrtc/sctp/forward_tsn/StreamEntry.zig");

    _ = @import("udp/webrtc/sctp/heartbeat/Probe.zig");

    _ = @import("udp/webrtc/sctp/init/Builder.zig");
    _ = @import("udp/webrtc/sctp/init/Fixed.zig");
    _ = @import("udp/webrtc/sctp/init/Initiation.zig");

    _ = @import("udp/webrtc/sctp/packet/Packet.zig");
    _ = @import("udp/webrtc/sctp/packet/Writer.zig");

    _ = @import("udp/webrtc/sctp/parameter/Iterator.zig");
    _ = @import("udp/webrtc/sctp/parameter/Parameter.zig");
    _ = @import("udp/webrtc/sctp/parameter/type.zig");
    _ = @import("udp/webrtc/sctp/parameter/unknown_action.zig");

    _ = @import("udp/webrtc/sctp/reassembly/Limits.zig");
    _ = @import("udp/webrtc/sctp/reassembly/Message.zig");
    _ = @import("udp/webrtc/sctp/reassembly/Partial.zig");
    _ = @import("udp/webrtc/sctp/reassembly/Pending.zig");
    _ = @import("udp/webrtc/sctp/reassembly/Reassembler.zig");

    _ = @import("udp/webrtc/sctp/receive_queue/ReceiveQueue.zig");
    _ = @import("udp/webrtc/sctp/receive_queue/Run.zig");
    _ = @import("udp/webrtc/sctp/receive_queue/outcome.zig");

    _ = @import("udp/webrtc/sctp/reconfig/AddStreams.zig");
    _ = @import("udp/webrtc/sctp/reconfig/IncomingReset.zig");
    _ = @import("udp/webrtc/sctp/reconfig/OutgoingFields.zig");
    _ = @import("udp/webrtc/sctp/reconfig/OutgoingReset.zig");
    _ = @import("udp/webrtc/sctp/reconfig/Response.zig");
    _ = @import("udp/webrtc/sctp/reconfig/result.zig");

    _ = @import("udp/webrtc/sctp/rto/Config.zig");
    _ = @import("udp/webrtc/sctp/rto/Estimator.zig");

    _ = @import("udp/webrtc/sctp/sack/Fields.zig");
    _ = @import("udp/webrtc/sctp/sack/GapAckBlock.zig");
    _ = @import("udp/webrtc/sctp/sack/Sack.zig");

    _ = @import("udp/webrtc/sctp/send_queue/Limits.zig");
    _ = @import("udp/webrtc/sctp/send_queue/Outgoing.zig");
    _ = @import("udp/webrtc/sctp/send_queue/Outstanding.zig");
    _ = @import("udp/webrtc/sctp/send_queue/Reliability.zig");
    _ = @import("udp/webrtc/sctp/send_queue/SackOutcome.zig");
    _ = @import("udp/webrtc/sctp/send_queue/SendQueue.zig");
    _ = @import("udp/webrtc/sctp/send_queue/state.zig");

    _ = @import("udp/webrtc/sctp/teardown/Abort.zig");

    _ = @import("udp/webrtc/sdp/address.zig");
    _ = @import("udp/webrtc/sdp/answer.zig");
    _ = @import("udp/webrtc/sdp/attribute.zig");
    _ = @import("udp/webrtc/sdp/builder.zig");
    _ = @import("udp/webrtc/sdp/candidate.zig");
    _ = @import("udp/webrtc/sdp/direction.zig");
    _ = @import("udp/webrtc/sdp/fingerprint.zig");
    _ = @import("udp/webrtc/sdp/fmtp.zig");
    _ = @import("udp/webrtc/sdp/format.zig");
    _ = @import("udp/webrtc/sdp/line.zig");
    _ = @import("udp/webrtc/sdp/media.zig");
    _ = @import("udp/webrtc/sdp/media_answer.zig");
    _ = @import("udp/webrtc/sdp/media_offer.zig");
    _ = @import("udp/webrtc/sdp/offer.zig");
    _ = @import("udp/webrtc/sdp/rtcp_feedback.zig");
    _ = @import("udp/webrtc/sdp/rtpmap.zig");
    _ = @import("udp/webrtc/sdp/session.zig");
    _ = @import("udp/webrtc/sdp/setup.zig");

    _ = @import("udp/webrtc/sdp/address/Connection.zig");
    _ = @import("udp/webrtc/sdp/address/family.zig");

    _ = @import("udp/webrtc/sdp/answer/Answer.zig");
    _ = @import("udp/webrtc/sdp/answer/Config.zig");

    _ = @import("udp/webrtc/sdp/attribute/Attribute.zig");
    _ = @import("udp/webrtc/sdp/attribute/Iterator.zig");

    _ = @import("udp/webrtc/sdp/builder/Builder.zig");

    _ = @import("udp/webrtc/sdp/candidate/Parsed.zig");

    _ = @import("udp/webrtc/sdp/fingerprint/Fingerprint.zig");
    _ = @import("udp/webrtc/sdp/fingerprint/function.zig");

    _ = @import("udp/webrtc/sdp/fmtp/Fmtp.zig");

    _ = @import("udp/webrtc/sdp/format/Format.zig");
    _ = @import("udp/webrtc/sdp/format/List.zig");

    _ = @import("udp/webrtc/sdp/line/Iterator.zig");
    _ = @import("udp/webrtc/sdp/line/Line.zig");
    _ = @import("udp/webrtc/sdp/line/Walker.zig");
    _ = @import("udp/webrtc/sdp/line/kind.zig");

    _ = @import("udp/webrtc/sdp/media/Media.zig");

    _ = @import("udp/webrtc/sdp/media_answer/Section.zig");
    _ = @import("udp/webrtc/sdp/media_answer/Transport.zig");

    _ = @import("udp/webrtc/sdp/media_offer/MediaOffer.zig");
    _ = @import("udp/webrtc/sdp/media_offer/kind.zig");

    _ = @import("udp/webrtc/sdp/offer/Offer.zig");
    _ = @import("udp/webrtc/sdp/offer/Scope.zig");

    _ = @import("udp/webrtc/sdp/rtcp_feedback/Entries.zig");
    _ = @import("udp/webrtc/sdp/rtcp_feedback/Feedback.zig");

    _ = @import("udp/webrtc/sdp/rtpmap/RtpMap.zig");

    _ = @import("udp/webrtc/sdp/session/Description.zig");
    _ = @import("udp/webrtc/sdp/session/Section.zig");

    _ = @import("udp/webrtc/stun/binding.zig");
    _ = @import("udp/webrtc/stun/message.zig");

    _ = @import("udp/webrtc/stun/message/Attribute.zig");
    _ = @import("udp/webrtc/stun/message/AttributeIterator.zig");
    _ = @import("udp/webrtc/stun/message/Message.zig");
    _ = @import("udp/webrtc/stun/message/Writer.zig");
    _ = @import("udp/webrtc/stun/message/attribute_type.zig");
    _ = @import("udp/webrtc/stun/message/class.zig");
    _ = @import("udp/webrtc/stun/message/fingerprint_state.zig");
    _ = @import("udp/webrtc/stun/message/integrity_state.zig");
    _ = @import("udp/webrtc/stun/message/method.zig");

    _ = @import("udp/webrtc/table/Slot.zig");
    _ = @import("udp/webrtc/table/Table.zig");

    _ = @import("udp/webrtc/timer/Deadlines.zig");
    _ = @import("udp/webrtc/timer/kind.zig");

    _ = @import("uds/Config.zig");
    _ = @import("uds/Server.zig");
    _ = @import("uds/Uds.zig");
    _ = @import("uds/frame.zig");
    _ = @import("uds/handler.zig");
    _ = @import("uds/serve.zig");

    _ = @import("utils/Multipart.zig");
    _ = @import("utils/MultipartField.zig");
    _ = @import("utils/available.zig");
    _ = @import("utils/base32.zig");
    _ = @import("utils/base64.zig");
    _ = @import("utils/charsets.zig");
    _ = @import("utils/date_and_time.zig");
    _ = @import("utils/file.zig");
    _ = @import("utils/generator.zig");
    _ = @import("utils/ignore_sigpipe.zig");
    _ = @import("utils/media_type.zig");
    _ = @import("utils/peer_address.zig");

    _ = @import("utils/cache/CacheEntry.zig");
    _ = @import("utils/cache/CacheRegistry.zig");
    _ = @import("utils/cache/CacheSize.zig");
    _ = @import("utils/cache/ResponseCache.zig");
    _ = @import("utils/cache/async.zig");

    _ = @import("utils/check/string.zig");

    _ = @import("utils/compression/compression.zig");
    _ = @import("utils/compression/level.zig");
    _ = @import("utils/compression/negotiate.zig");
    _ = @import("utils/compression/policy.zig");

    _ = @import("utils/compression/brotli/BitReader.zig");
    _ = @import("utils/compression/brotli/BitWriter.zig");
    _ = @import("utils/compression/brotli/BlockCategory.zig");
    _ = @import("utils/compression/brotli/Command.zig");
    _ = @import("utils/compression/brotli/Decoder.zig");
    _ = @import("utils/compression/brotli/DictIndex.zig");
    _ = @import("utils/compression/brotli/DistanceRing.zig");
    _ = @import("utils/compression/brotli/HuffmanDecoder.zig");
    _ = @import("utils/compression/brotli/LitModel.zig");
    _ = @import("utils/compression/brotli/TreeCode.zig");
    _ = @import("utils/compression/brotli/brotli.zig");
    _ = @import("utils/compression/brotli/context.zig");
    _ = @import("utils/compression/brotli/dictionary.zig");
    _ = @import("utils/compression/brotli/dictionary_gen.zig");
    _ = @import("utils/compression/brotli/distance.zig");
    _ = @import("utils/compression/brotli/encoder.zig");
    _ = @import("utils/compression/brotli/huffman.zig");
    _ = @import("utils/compression/brotli/prefix_read.zig");
    _ = @import("utils/compression/brotli/prefix_write.zig");
    _ = @import("utils/compression/brotli/tables.zig");
    _ = @import("utils/compression/brotli/transform.zig");

    _ = @import("utils/compression/flate/FastBitWriter.zig");
    _ = @import("utils/compression/flate/flate.zig");
    _ = @import("utils/compression/flate/flate_fast.zig");

    _ = @import("utils/http/Range.zig");
    _ = @import("utils/http/RangeSpec.zig");
    _ = @import("utils/http/content.zig");
    _ = @import("utils/http/encoding.zig");
    _ = @import("utils/http/method.zig");
    _ = @import("utils/http/range_header.zig");
    _ = @import("utils/http/status.zig");

    _ = @import("utils/pwhash/argon2.zig");
    _ = @import("utils/pwhash/bcrypt.zig");
    _ = @import("utils/pwhash/pbkdf2.zig");
    _ = @import("utils/pwhash/scrypt.zig");

    _ = @import("utils/socket/pair.zig");
    _ = @import("utils/socket/path.zig");
    _ = @import("utils/socket/poll.zig");

    _ = @import("utils/static/StaticCache.zig");
    _ = @import("utils/static/StaticCacheRegistry.zig");
    _ = @import("utils/static/StaticHit.zig");
    _ = @import("utils/static/StaticSibling.zig");
    _ = @import("utils/static/StaticSlot.zig");
    _ = @import("utils/static/StaticVariant.zig");
    _ = @import("utils/static/cache_descriptor.zig");
    _ = @import("utils/static/cache_header.zig");
    _ = @import("utils/static/cache_path.zig");
    _ = @import("utils/static/install_result.zig");
    _ = @import("utils/static/static.zig");

    if (builtin.target.os.tag == .linux) {
        _ = @import("multiplexers/tls_conn.zig");

        _ = @import("multiplexers/tls_conn/Transport.zig");

        _ = @import("tcp/dispatch/UringWorker.zig");
        _ = @import("tcp/dispatch/epoll.zig");
        _ = @import("tcp/dispatch/uring.zig");

        _ = @import("tcp/fix/ring.zig");

        _ = @import("tcp/fix/dispatch/UringWorker.zig");
        _ = @import("tcp/fix/dispatch/epoll.zig");
        _ = @import("tcp/fix/dispatch/uring.zig");

        _ = @import("tcp/http1/tls_mux.zig");

        _ = @import("tcp/http1/dispatch/UringTlsConn.zig");
        _ = @import("tcp/http1/dispatch/epoll.zig");
        _ = @import("tcp/http1/dispatch/uring.zig");

        _ = @import("tcp/http1/tls_mux/AcceptOpts.zig");
        _ = @import("tcp/http1/tls_mux/TlsConn.zig");
        _ = @import("tcp/http1/tls_mux/WorkerCtx.zig");

        _ = @import("tcp/http2/tls_mux.zig");

        _ = @import("tcp/http2/dispatch/UringTlsConn.zig");

        _ = @import("tcp/http2/grpc/tls_mux.zig");

        _ = @import("tcp/http2/grpc/dispatch/UringTlsConn.zig");

        _ = @import("tcp/http2/grpc/tls_mux/AcceptOpts.zig");
        _ = @import("tcp/http2/grpc/tls_mux/TlsConn.zig");
        _ = @import("tcp/http2/grpc/tls_mux/WorkerCtx.zig");

        _ = @import("tcp/http2/tls_mux/AcceptOpts.zig");
        _ = @import("tcp/http2/tls_mux/TlsConn.zig");
        _ = @import("tcp/http2/tls_mux/WorkerCtx.zig");

        _ = @import("udp/dispatch/epoll.zig");
        _ = @import("udp/dispatch/uring.zig");

        _ = @import("udp/http3/dispatch/UringTx.zig");
        _ = @import("udp/http3/dispatch/epoll.zig");
        _ = @import("udp/http3/dispatch/uring.zig");

        _ = @import("udp/webrtc/dispatch/epoll.zig");
        _ = @import("udp/webrtc/dispatch/epoll/Listener.zig");
        _ = @import("udp/webrtc/dispatch/group.zig");
        _ = @import("udp/webrtc/dispatch/uring.zig");
        _ = @import("udp/webrtc/dispatch/uring/Ring.zig");
    }
}

