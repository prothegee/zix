//! ZIX Webrtc sctp association Association
//!
//! ### file: src/zix/udp/webrtc/sctp/association/Association.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One SCTP association over one DTLS connection.
//!
//! ### note:
//!
//! Usage:
//! ```zig
//! var peer = try Association.init(allocator, .{}, secret, identity);
//! defer peer.deinit();
//!
//! var out: [1200]u8 = undefined;
//! const outcome = try peer.handle(datagram, now_ms, &out);
//! if (outcome.reply) |reply| try dtls.write(reply);
//!
//! while (try peer.nextMessage()) |message| handle(message);
//! ```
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

const std = @import("std");
const Config = @import("Config.zig");
const Identity = @import("Identity.zig");
const Outcome = @import("Outcome.zig");
const SendOptions = @import("SendOptions.zig");
const State = @import("state.zig").State;
const association = @import("../association.zig");
const checksum = @import("../checksum.zig");
const chunk = @import("../chunk.zig");
const congestion = @import("../congestion.zig");
const cookie = @import("../cookie.zig");
const data = @import("../data.zig");
const error_cause = @import("../error_cause.zig");
const forward_tsn = @import("../forward_tsn.zig");
const heartbeat = @import("../heartbeat.zig");
const initiation = @import("../init.zig");
const packet = @import("../packet.zig");
const reassembly = @import("../reassembly.zig");
const receive_queue = @import("../receive_queue.zig");
const rto = @import("../rto.zig");
const sack = @import("../sack.zig");
const send_queue = @import("../send_queue.zig");
const serial = @import("../serial.zig");
const teardown = @import("../teardown.zig");

// --------------------------------------------------------- //
// Fields:

allocator: std.mem.Allocator,
config: Config,
state: State,
signer: cookie.Signer,
/// This endpoint's tag, which every packet from the peer must carry.
local: Identity,
/// The peer's tag, which every packet this endpoint sends carries.
peer_tag: u32,
/// Streams actually usable, being the lesser of what each side asked for.
outbound_streams: u16,
inbound_streams: u16,
/// The peer's last advertised receive window.
peer_rwnd: u32,
/// The first TSN the peer said it would use. Kept because the RFC 6525 request sequence
/// numbering starts there, and only the handshake ever sees it.
peer_initial_tsn: u32,
peer_forward_tsn: bool,
peer_reconfig: bool,
send: send_queue.SendQueue,
receive: receive_queue.ReceiveQueue,
reassembler: reassembly.Reassembler,
window: congestion.Window,
timer: rto.Estimator,
/// Next stream sequence number per outbound stream.
next_sequence: []u16,

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// Map a send queue error onto the same condition of this module.
fn sendQueueError(err: send_queue.SendQueue.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_SctpSendQueue_NoSpace => Error.ZixWebrtc_SctpAssociation_NoSpace,
        error.ZixWebrtc_SctpSendQueue_NoUserData => Error.ZixWebrtc_SctpAssociation_NoUserData,
        error.ZixWebrtc_SctpSendQueue_OutOfMemory => Error.ZixWebrtc_SctpAssociation_OutOfMemory,
    };
}

fn allocInitError(err: std.mem.Allocator.Error) InitError {
    @branchHint(.cold);

    return switch (err) {
        error.OutOfMemory => InitError.ZixWebrtc_SctpAssociation_OutOfMemory,
    };
}

/// Map a Reassembler error onto the same condition of this module.
fn reassemblerError(err: reassembly.Reassembler.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_SctpReassembly_MessageTooLarge => {
            return Error.ZixWebrtc_SctpAssociation_MessageTooLarge;
        },
        error.ZixWebrtc_SctpReassembly_NoSpace => Error.ZixWebrtc_SctpAssociation_NoSpace,
        error.ZixWebrtc_SctpReassembly_OutOfMemory => {
            return Error.ZixWebrtc_SctpAssociation_OutOfMemory;
        },
        error.ZixWebrtc_SctpReassembly_ProtocolViolation => {
            return Error.ZixWebrtc_SctpAssociation_ProtocolViolation;
        },
    };
}

/// An INIT arrived, so answer with an INIT ACK and keep no state.
fn onInit(self: *Self, item: chunk.Chunk, now_ms: u64, out: []u8) Error!Outcome {
    const request = initiation.read(item.value) catch |err| switch (err) {
        else => return .{},
    };

    var body: [association.MAX_REPLY_BYTES]u8 = undefined;
    var builder = initiation.Builder.begin(
        &body,
        self.localFixed(),
    ) catch |err| switch (err) {
        else => return Error.ZixWebrtc_SctpAssociation_NoSpace,
    };

    builder.addForwardTsnSupported() catch |err| switch (err) {
        else => return Error.ZixWebrtc_SctpAssociation_NoSpace,
    };
    builder.addSupportedExtensions(
        &.{ .RE_CONFIG, .FORWARD_TSN },
    ) catch |err| switch (err) {
        else => return Error.ZixWebrtc_SctpAssociation_NoSpace,
    };

    var blob: [cookie.COOKIE_LEN]u8 = undefined;
    const signed = self.signer.sign(.{
        .local_port = self.config.local_port,
        .peer_port = self.config.remote_port,
        .peer = request.fixed,
        .local = self.localFixed(),
        .peer_forward_tsn = request.supportsForwardTsn(),
        .peer_reconfig = request.supportsReconfig(),
        .issued_ms = now_ms,
    }, &blob) catch |err| switch (err) {
        else => return Error.ZixWebrtc_SctpAssociation_NoSpace,
    };

    builder.addStateCookie(signed) catch |err| switch (err) {
        else => return Error.ZixWebrtc_SctpAssociation_NoSpace,
    };

    // The answer carries the peer's tag even though nothing is remembered about it.
    return .{
        .reply = try self.buildPacket(
            out,
            request.fixed.initiate_tag,
            .INIT_ACK,
            0,
            builder.chunkValue(),
        ),
    };
}

/// An INIT ACK arrived, so echo its cookie back.
fn onInitAck(self: *Self, item: chunk.Chunk, now_ms: u64, out: []u8) Error!Outcome {
    _ = now_ms;

    if (self.state != .COOKIE_WAIT) return .{};

    const answer = initiation.read(item.value) catch |err| switch (err) {
        else => return .{},
    };
    const blob = answer.stateCookie() orelse return .{};

    self.adopt(answer);
    self.state = .COOKIE_ECHOED;

    return .{ .reply = try self.buildPacket(out, self.peer_tag, .COOKIE_ECHO, 0, blob) };
}

/// A COOKIE ECHO arrived, so verify it and build the association from what it carried.
fn onCookieEcho(
    self: *Self,
    item: chunk.Chunk,
    now_ms: u64,
    out: []u8,
) Error!Outcome {
    switch (self.signer.verify(item.value, now_ms)) {
        .VALID => |contents| {
            if (contents.local_port != self.config.local_port) return .{};
            if (contents.peer_port != self.config.remote_port) return .{};

            self.adoptCookie(contents);
            self.state = .ESTABLISHED;

            return .{
                .reply = try self.buildPacket(out, self.peer_tag, .COOKIE_ACK, 0, &.{}),
                .established = true,
            };
        },
        .STALE => |staleness_ms| {
            var body: [16]u8 = undefined;

            // The cause measures in microseconds while every timer here is in milliseconds.
            const causes = error_cause.writeStaleCookie(&body, @intCast(@min(
                staleness_ms *| 1_000,
                std.math.maxInt(u32),
            ))) catch |err| switch (err) {
                else => return Error.ZixWebrtc_SctpAssociation_NoSpace,
            };

            return .{ .reply = try self.buildPacket(out, self.peer_tag, .ERROR, 0, causes) };
        },
        .INVALID => return .{},
    }
}

/// A DATA chunk arrived.
fn onData(self: *Self, item: chunk.Chunk, outcome: *Outcome) Error!void {
    const arriving = data.read(item.flags, item.value) catch |err| switch (err) {
        else => return,
    };

    if (arriving.stream_identifier >= self.inbound_streams) return;

    switch (self.receive.record(arriving.tsn)) {
        .RECORDED => {},
        .DUPLICATE, .DROPPED => return,
    }

    self.reassembler.accept(arriving) catch |err| switch (err) {
        // Refused for space, so the TSN must not stay acknowledged or the peer will never
        // send it again.
        error.ZixWebrtc_SctpReassembly_NoSpace => return,
        error.ZixWebrtc_SctpReassembly_MessageTooLarge,
        error.ZixWebrtc_SctpReassembly_OutOfMemory,
        error.ZixWebrtc_SctpReassembly_ProtocolViolation,
        => return reassemblerError(err),
    };

    outcome.delivered = true;
}

/// A SACK arrived.
fn onSack(self: *Self, item: chunk.Chunk, now_ms: u64) void {
    const report = sack.read(item.value) catch |err| switch (err) {
        else => return,
    };
    const result = self.send.onSack(report, now_ms);

    self.peer_rwnd = report.advertised_rwnd;

    if (result.rtt_sample_ms) |sample| self.timer.measure(sample);
    if (result.newly_acked_bytes > 0) self.window.onAck(
        result.newly_acked_bytes,
        result.flight_before,
    );
    if (result.fast_retransmit) self.window.onLoss();
    if (result.all_acked) self.window.onFullyAcked();
}

/// A FORWARD TSN arrived, so skip past what the peer gave up on.
fn onForwardTsn(self: *Self, item: chunk.Chunk, outcome: *Outcome) void {
    const skip = forward_tsn.read(item.value) catch |err| switch (err) {
        else => return,
    };

    self.receive.skipTo(skip.new_cumulative_tsn);
    _ = self.reassembler.skipTo(skip.new_cumulative_tsn);

    outcome.delivered = true;
}

/// A HEARTBEAT arrived, so send its blob straight back.
fn onHeartbeat(self: *Self, item: chunk.Chunk, out: []u8) Error!Outcome {
    const info = heartbeat.readInfo(item.value) catch |err| switch (err) {
        else => return .{},
    };

    var body: [association.MAX_REPLY_BYTES]u8 = undefined;
    const value = heartbeat.writeInfo(
        &body,
        info,
    ) catch |err| switch (err) {
        else => return Error.ZixWebrtc_SctpAssociation_NoSpace,
    };

    return .{ .reply = try self.buildPacket(out, self.peer_tag, .HEARTBEAT_ACK, 0, value) };
}

/// A SHUTDOWN arrived.
fn onShutdown(self: *Self, item: chunk.Chunk, out: []u8) Error!Outcome {
    _ = teardown.readShutdown(item.value) catch |err| switch (err) {
        else => return .{},
    };

    self.state = .SHUTDOWN_ACK_SENT;

    return .{ .reply = try self.buildPacket(out, self.peer_tag, .SHUTDOWN_ACK, 0, &.{}) };
}

/// A SHUTDOWN ACK arrived, so close and say so.
fn onShutdownAck(self: *Self, out: []u8) Error!Outcome {
    self.state = .CLOSED;

    return .{
        .reply = try self.buildPacket(
            out,
            self.peer_tag,
            .SHUTDOWN_COMPLETE,
            teardown.teardownFlags(false),
            &.{},
        ),
        .closed = true,
    };
}

/// This endpoint's own fixed initiation fields.
fn localFixed(self: Self) initiation.Fixed {
    return .{
        .initiate_tag = self.local.tag,
        .advertised_rwnd = self.config.advertised_rwnd,
        .outbound_streams = self.config.outbound_streams,
        .inbound_streams = self.config.inbound_streams,
        .initial_tsn = self.local.initial_tsn,
    };
}

/// Take on what the peer announced in an INIT ACK.
fn adopt(self: *Self, answer: initiation.Initiation) void {
    self.peer_tag = answer.fixed.initiate_tag;
    self.peer_rwnd = answer.fixed.advertised_rwnd;
    self.peer_initial_tsn = answer.fixed.initial_tsn;
    self.peer_forward_tsn = answer.supportsForwardTsn();
    self.peer_reconfig = answer.supportsReconfig();

    // RFC 9260 5.1.1: each side ends up with the lesser of what it asked for and what the
    // other offered, in each direction.
    self.outbound_streams = @min(self.config.outbound_streams, answer.fixed.inbound_streams);
    self.inbound_streams = @min(self.config.inbound_streams, answer.fixed.outbound_streams);

    self.receive = receive_queue.ReceiveQueue.init(answer.fixed.initial_tsn);
    self.reassembler.deinit();
    self.reassembler = reassembly.Reassembler.init(
        self.allocator,
        self.config.reassembly_limits,
        answer.fixed.initial_tsn,
    );
}

/// Take on what the state cookie carried.
fn adoptCookie(self: *Self, contents: cookie.Contents) void {
    self.peer_tag = contents.peer.initiate_tag;
    self.peer_rwnd = contents.peer.advertised_rwnd;
    self.peer_initial_tsn = contents.peer.initial_tsn;
    self.peer_forward_tsn = contents.peer_forward_tsn;
    self.peer_reconfig = contents.peer_reconfig;

    self.outbound_streams = @min(self.config.outbound_streams, contents.peer.inbound_streams);
    self.inbound_streams = @min(self.config.inbound_streams, contents.peer.outbound_streams);

    self.receive = receive_queue.ReceiveQueue.init(contents.peer.initial_tsn);
    self.reassembler.deinit();
    self.reassembler = reassembly.Reassembler.init(
        self.allocator,
        self.config.reassembly_limits,
        contents.peer.initial_tsn,
    );
}

/// Whether a packet carries a verification tag this association accepts (RFC 9260 8.5).
fn tagAccepted(self: Self, incoming: packet.Packet) bool {
    const first = incoming.firstChunkType();

    // An INIT cannot carry a tag, because its sender does not have one yet.
    if (first == .INIT) return incoming.verification_tag == 0;

    // Before the handshake completes there is no tag to check against for the answers that
    // carry the peer's own, so those are accepted on their content instead.
    if (self.state == .COOKIE_WAIT and first == .INIT_ACK) return true;

    return incoming.verification_tag == self.local.tag;
}

/// Wrap one chunk in a packet.
fn buildPacket(
    self: Self,
    out: []u8,
    verification_tag: u32,
    kind: chunk.Type,
    flags: u8,
    value: []const u8,
) Error![]const u8 {
    var writer = packet.Writer.init(
        out,
        self.config.local_port,
        self.config.remote_port,
        verification_tag,
    ) catch |err| switch (err) {
        else => return Error.ZixWebrtc_SctpAssociation_NoSpace,
    };

    writer.addChunk(kind, flags, value) catch |err| switch (err) {
        else => return Error.ZixWebrtc_SctpAssociation_NoSpace,
    };

    return writer.finish() catch |err| switch (err) {
        else => return Error.ZixWebrtc_SctpAssociation_NoSpace,
    };
}

/// Build the acknowledgement for what has arrived.
fn buildSack(self: *Self, out: []u8) Error![]const u8 {
    var body: [receive_queue.MAX_SACK_VALUE_LEN]u8 = undefined;
    const value = self.receive.writeSack(
        &body,
        self.config.advertised_rwnd,
    ) catch |err| switch (err) {
        else => return Error.ZixWebrtc_SctpAssociation_NoSpace,
    };

    return self.buildPacket(out, self.peer_tag, .SACK, 0, value);
}

// --------------------------------------------------------- //
// Public:

/// What `init` can raise.
pub const InitError = error{
    /// The allocator has no memory left.
    ZixWebrtc_SctpAssociation_OutOfMemory,
};

pub const Error = InitError || error{
    /// A message grew past the reassembly limit.
    ZixWebrtc_SctpAssociation_MessageTooLarge,
    /// The output buffer is too small for the reply that had to go out.
    ZixWebrtc_SctpAssociation_NoSpace,
    /// A DATA chunk must carry at least one byte.
    ZixWebrtc_SctpAssociation_NoUserData,
    /// Sending is not possible in the current state.
    ZixWebrtc_SctpAssociation_NotEstablished,
    /// The peer did something the protocol does not allow.
    ZixWebrtc_SctpAssociation_ProtocolViolation,
};

/// Build one association. Which side it plays is decided by whether `connect` is called.
///
/// Param:
/// allocator - std.mem.Allocator (must reclaim, the queues free as they drain)
/// config - Config
/// secret - [cookie.SECRET_LEN]u8 (for signing state cookies)
/// local - Identity
///
/// Return:
/// - Association in CLOSED, waiting
/// - Error.ZixWebrtc_SctpAssociation_OutOfMemory
pub fn init(
    allocator: std.mem.Allocator,
    config: Config,
    secret: [cookie.SECRET_LEN]u8,
    local: Identity,
) InitError!Self {
    const sequences = allocator.alloc(
        u16,
        config.outbound_streams,
    ) catch |err| return allocInitError(err);
    @memset(sequences, 0);

    return .{
        .allocator = allocator,
        .config = config,
        .state = .CLOSED,
        .signer = cookie.Signer.init(secret),
        .local = local,
        .peer_tag = 0,
        .outbound_streams = config.outbound_streams,
        .inbound_streams = config.inbound_streams,
        .peer_rwnd = initiation.MIN_ADVERTISED_RWND,
        .peer_initial_tsn = 0,
        .peer_forward_tsn = false,
        .peer_reconfig = false,
        .send = send_queue.SendQueue.init(allocator, config.send_limits, local.initial_tsn),
        .receive = receive_queue.ReceiveQueue.init(0),
        .reassembler = reassembly.Reassembler.init(allocator, config.reassembly_limits, 0),
        .window = congestion.Window.init(.{ .path_max_bytes = config.path_max_bytes }),
        .timer = rto.Estimator.init(config.rto),
        .next_sequence = sequences,
    };
}

/// Free everything the association holds.
///
/// Return:
/// - void
pub fn deinit(self: *Self) void {
    self.send.deinit();
    self.reassembler.deinit();
    self.allocator.free(self.next_sequence);
}

/// Build and send the INIT that opens an association.
///
/// Param:
/// out - []u8 (at least MAX_REPLY_BYTES)
///
/// Return:
/// - []const u8, the packet to send
/// - Error.ZixWebrtc_SctpAssociation_NoSpace
pub fn connect(self: *Self, out: []u8) Error![]const u8 {
    var body: [association.MAX_REPLY_BYTES]u8 = undefined;
    var builder = initiation.Builder.begin(
        &body,
        self.localFixed(),
    ) catch |err| switch (err) {
        else => return Error.ZixWebrtc_SctpAssociation_NoSpace,
    };

    builder.addForwardTsnSupported() catch |err| switch (err) {
        else => return Error.ZixWebrtc_SctpAssociation_NoSpace,
    };
    builder.addSupportedExtensions(
        &.{ .RE_CONFIG, .FORWARD_TSN },
    ) catch |err| switch (err) {
        else => return Error.ZixWebrtc_SctpAssociation_NoSpace,
    };

    // A packet carrying an INIT has a zero verification tag: the peer's tag is not known yet.
    const reply = try self.buildPacket(out, 0, .INIT, 0, builder.chunkValue());
    self.state = .COOKIE_WAIT;

    return reply;
}

/// Handle one SCTP packet.
///
/// Note:
/// - The reply borrows `out`, so copy it before the next call.
///
/// Param:
/// datagram - []const u8 (payload of one DTLS record)
/// now_ms - u64 (monotonic milliseconds)
/// out - []u8 (at least MAX_REPLY_BYTES for the handshake, the path maximum for data)
///
/// Return:
/// - Outcome
/// - Error.ZixWebrtc_SctpAssociation_ProtocolViolation,
///   Error.ZixWebrtc_SctpAssociation_MessageTooLarge, Error.ZixWebrtc_SctpAssociation_NoSpace,
///   Error.ZixWebrtc_SctpAssociation_OutOfMemory
pub fn handle(
    self: *Self,
    datagram: []const u8,
    now_ms: u64,
    out: []u8,
) Error!Outcome {
    const incoming = packet.parse(datagram) catch |err| switch (err) {
        else => return .{},
    };

    if (!self.tagAccepted(incoming)) return .{};

    var outcome: Outcome = .{};
    var iterator = incoming.chunks();

    while (iterator.next()) |item| {
        switch (item.kind) {
            .INIT => return self.onInit(item, now_ms, out),
            .INIT_ACK => return self.onInitAck(item, now_ms, out),
            .COOKIE_ECHO => return self.onCookieEcho(item, now_ms, out),
            .COOKIE_ACK => {
                if (self.state == .COOKIE_ECHOED) {
                    self.state = .ESTABLISHED;
                    outcome.established = true;
                }
            },
            .DATA => try self.onData(item, &outcome),
            .SACK => self.onSack(item, now_ms),
            .FORWARD_TSN => self.onForwardTsn(item, &outcome),
            .HEARTBEAT => return self.onHeartbeat(item, out),
            .HEARTBEAT_ACK => {},
            // Handed up rather than handled here, because what a stream reset means is a
            // data channel question (RFC 8831 6.7). Only the first one in a packet is taken,
            // and RFC 6525 3.1 never bundles two.
            .RE_CONFIG => {
                if (outcome.reconfig == null) outcome.reconfig = item.value;
            },
            // Known, and nothing is done with them here. Congestion notification is not
            // implemented, padding exists only to make a probe the right size, and an ERROR
            // is not fatal on its own.
            .ECNE, .CWR, .PAD, .ERROR => {},
            .SHUTDOWN => return self.onShutdown(item, out),
            .SHUTDOWN_ACK => return self.onShutdownAck(out),
            .SHUTDOWN_COMPLETE => {
                self.state = .CLOSED;
                outcome.closed = true;
            },
            .ABORT => {
                self.state = .CLOSED;
                outcome.aborted = true;

                return outcome;
            },
            else => {
                // An unknown type says in its own number what to do with it, and both skip
                // actions are handled by simply reading the next chunk.
                switch (chunk.unknownAction(item.kind)) {
                    .STOP, .STOP_AND_REPORT => return outcome,
                    .SKIP, .SKIP_AND_REPORT => continue,
                }
            },
        }
    }

    if (incoming.find(.DATA) != null) {
        outcome.reply = try self.buildSack(out);
    }

    return outcome;
}

/// The next message the peer has completed.
///
/// Note:
/// - Call in a loop until it returns null. The payload is valid until the next call.
///
/// Return:
/// - ?reassembly.Message
/// - Error.ZixWebrtc_SctpAssociation_ProtocolViolation,
///   Error.ZixWebrtc_SctpAssociation_MessageTooLarge,
///   Error.ZixWebrtc_SctpAssociation_OutOfMemory
pub fn nextMessage(self: *Self) Error!?reassembly.Message {
    return self.reassembler.next() catch |err| reassemblerError(err);
}

/// Queue a message for sending, fragmenting it if it does not fit one packet.
///
/// Param:
/// stream_identifier - u16
/// payload - []const u8 (copied, so the caller's buffer may be reused)
/// options - SendOptions
/// now_ms - u64 (monotonic milliseconds)
///
/// Return:
/// - void
/// - Error.ZixWebrtc_SctpAssociation_NotEstablished if the association is not up
/// - Error.ZixWebrtc_SctpAssociation_NoUserData if the payload is empty
/// - Error.ZixWebrtc_SctpAssociation_ProtocolViolation if the stream is outside what was
///   negotiated
/// - Error.ZixWebrtc_SctpAssociation_NoSpace, Error.ZixWebrtc_SctpAssociation_OutOfMemory
pub fn sendMessage(
    self: *Self,
    stream_identifier: u16,
    payload: []const u8,
    options: SendOptions,
    now_ms: u64,
) Error!void {
    if (self.state != .ESTABLISHED) return Error.ZixWebrtc_SctpAssociation_NotEstablished;
    if (payload.len == 0) return Error.ZixWebrtc_SctpAssociation_NoUserData;
    if (stream_identifier >= self.outbound_streams) {
        return Error.ZixWebrtc_SctpAssociation_ProtocolViolation;
    }

    const sequence = self.next_sequence[stream_identifier];
    const piece = self.maxPayloadBytes();

    var at: usize = 0;
    while (at < payload.len) {
        const end = @min(at + piece, payload.len);

        _ = self.send.append(.{
            .stream_identifier = stream_identifier,
            .stream_sequence = sequence,
            .payload_protocol = options.payload_protocol,
            .unordered = options.unordered,
            .beginning = at == 0,
            .ending = end == payload.len,
            .payload = payload[at..end],
            .reliability = options.reliability,
        }, now_ms) catch |err| return sendQueueError(err);

        at = end;
    }

    if (!options.unordered) {
        self.next_sequence[stream_identifier] = serial.StreamSequence.next(sequence);
    }
}

/// Build the next outbound packet from the send queue.
///
/// Note:
/// - Bundles as many chunks as the congestion window, the peer's window, and the path
///   maximum allow. Returns null when there is nothing to send or no room to send it.
///
/// Param:
/// now_ms - u64 (monotonic milliseconds)
/// out - []u8 (the path maximum)
///
/// Return:
/// - ?[]const u8, a packet to send
/// - Error.ZixWebrtc_SctpAssociation_NoSpace if the buffer cannot hold a common header
pub fn flush(self: *Self, now_ms: u64, out: []u8) Error!?[]const u8 {
    var writer = packet.Writer.init(
        out[0..@min(out.len, self.config.path_max_bytes)],
        self.config.local_port,
        self.config.remote_port,
        self.peer_tag,
    ) catch |err| switch (err) {
        else => return Error.ZixWebrtc_SctpAssociation_NoSpace,
    };

    while (self.send.nextToSend()) |item| {
        const cost = item.wireBytes();

        if (self.window.available(self.send.in_flight_bytes, self.peer_rwnd) < cost) break;
        if (writer.remaining() < cost) break;

        const outgoing = item.asData();
        const tsn = item.tsn;

        const body = writer.reserveChunk(
            .DATA,
            outgoing.flags(),
            outgoing.valueLen(),
        ) catch |err| switch (err) {
            else => break,
        };
        _ = data.write(body, outgoing) catch |err| switch (err) {
            else => break,
        };

        self.send.markSent(tsn, now_ms);
    }

    if (writer.isEmpty()) return null;

    return writer.finish() catch |err| switch (err) {
        else => return Error.ZixWebrtc_SctpAssociation_NoSpace,
    };
}

/// The retransmission timer expired.
///
/// Param:
/// now_ms - u64 (monotonic milliseconds)
///
/// Return:
/// - void
pub fn onRetransmitTimeout(self: *Self, now_ms: u64) void {
    self.send.onTimeout(now_ms);
    self.window.onTimeout();
    self.timer.backOff();
}

/// Start a graceful close.
///
/// Param:
/// out - []u8 (at least MAX_REPLY_BYTES)
///
/// Return:
/// - []const u8, the SHUTDOWN packet to send
/// - Error.ZixWebrtc_SctpAssociation_NotEstablished if the association was never up
/// - Error.ZixWebrtc_SctpAssociation_NoSpace
pub fn shutdown(self: *Self, out: []u8) Error![]const u8 {
    if (self.state != .ESTABLISHED) return Error.ZixWebrtc_SctpAssociation_NotEstablished;

    var body: [teardown.SHUTDOWN_VALUE_LEN]u8 = undefined;
    const value = teardown.writeShutdown(
        &body,
        self.receive.cumulative_tsn,
    ) catch |err| switch (err) {
        else => return Error.ZixWebrtc_SctpAssociation_NoSpace,
    };

    const reply = try self.buildPacket(out, self.peer_tag, .SHUTDOWN, 0, value);
    self.state = .SHUTDOWN_SENT;

    return reply;
}

/// Tear the association down immediately.
///
/// Param:
/// out - []u8 (at least MAX_REPLY_BYTES)
/// reason - []const u8 (goes out as a User-Initiated Abort cause, may be empty)
///
/// Return:
/// - []const u8, the ABORT packet to send
/// - Error.ZixWebrtc_SctpAssociation_NoSpace
pub fn abort(self: *Self, out: []u8, reason: []const u8) Error![]const u8 {
    var body: [association.MAX_REPLY_BYTES]u8 = undefined;
    const causes = error_cause.writeUserInitiatedAbort(
        &body,
        reason,
    ) catch |err| switch (err) {
        else => return Error.ZixWebrtc_SctpAssociation_NoSpace,
    };

    const reply = try self.buildPacket(
        out,
        self.peer_tag,
        .ABORT,
        teardown.teardownFlags(false),
        causes,
    );
    self.state = .CLOSED;

    return reply;
}

/// Build a FORWARD TSN for chunks the sender has given up on.
///
/// Note:
/// - Returns null when nothing has been abandoned, or when the peer never announced partial
///   reliability, in which case sending one would be a protocol violation (RFC 3758 3.1).
///
/// Param:
/// out - []u8 (at least MAX_REPLY_BYTES)
///
/// Return:
/// - ?[]const u8, the packet to send
/// - Error.ZixWebrtc_SctpAssociation_NoSpace
pub fn buildForwardTsn(self: *Self, out: []u8) Error!?[]const u8 {
    if (!self.peer_forward_tsn) return null;

    const point = self.send.forwardTsnPoint() orelse return null;

    var entries: [association.MAX_FORWARD_STREAMS]forward_tsn.StreamEntry = undefined;
    const listed = self.send.forwardTsnStreams(point, &entries);

    var body: [association.MAX_REPLY_BYTES]u8 = undefined;
    const value = forward_tsn.write(
        &body,
        point,
        listed,
    ) catch |err| switch (err) {
        else => return Error.ZixWebrtc_SctpAssociation_NoSpace,
    };

    const reply = try self.buildPacket(out, self.peer_tag, .FORWARD_TSN, 0, value);
    self.send.markForwarded(point);

    return reply;
}

/// Send a RE-CONFIG chunk built by the layer that owns the channels.
///
/// Note:
/// - Both sides must have listed RE-CONFIG in SUPPORTED-EXTENSIONS, which only the handshake
///   saw, so the check lives here (RFC 6525 5.1.1).
///
/// Param:
/// value - []const u8 (the whole chunk value, one or two reconfiguration parameters)
/// out - []u8 (at least MAX_REPLY_BYTES)
///
/// Return:
/// - []const u8, the packet to send
/// - Error.ZixWebrtc_SctpAssociation_NotEstablished if the association is not up
/// - Error.ZixWebrtc_SctpAssociation_ProtocolViolation if the peer never announced the extension
/// - Error.ZixWebrtc_SctpAssociation_NoSpace
pub fn sendReconfig(self: *Self, value: []const u8, out: []u8) Error![]const u8 {
    if (self.state != .ESTABLISHED) return Error.ZixWebrtc_SctpAssociation_NotEstablished;
    if (!self.peer_reconfig) return Error.ZixWebrtc_SctpAssociation_ProtocolViolation;

    return self.buildPacket(out, self.peer_tag, .RE_CONFIG, 0, value);
}

/// Put one outgoing stream's sequence numbering back to zero (RFC 6525 5.2.2 E3).
///
/// Note:
/// - Only the numbering is touched. Anything already queued for the stream keeps the number
///   it was given, which is why a reset is asked for after the queue has drained.
///
/// Param:
/// stream_identifier - u16
///
/// Return:
/// - void
pub fn resetOutboundStream(self: *Self, stream_identifier: u16) void {
    if (stream_identifier >= self.outbound_streams) return;

    self.next_sequence[stream_identifier] = 0;
}

/// The last TSN handed to a DATA chunk, which a reset request has to carry.
///
/// Return:
/// - u32
pub fn lastAssignedTsn(self: Self) u32 {
    return serial.Tsn.previous(self.send.next_tsn);
}

/// The highest TSN with nothing missing below it.
///
/// Return:
/// - u32
pub fn cumulativeTsn(self: Self) u32 {
    return self.receive.cumulative_tsn;
}

/// The first TSN the peer announced.
///
/// Return:
/// - u32, zero before the handshake completes
pub fn peerInitialTsn(self: Self) u32 {
    return self.peer_initial_tsn;
}

/// Whether the peer announced RFC 6525 support during the handshake.
///
/// Return:
/// - bool
pub fn supportsReconfig(self: Self) bool {
    return self.peer_reconfig;
}

/// Largest user payload one DATA chunk can carry on this path.
///
/// Return:
/// - usize
pub fn maxPayloadBytes(self: Self) usize {
    return self.config.path_max_bytes - packet.COMMON_HEADER_LEN - chunk.HEADER_LEN -
        data.FIXED_LEN;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const responder_secret: [cookie.SECRET_LEN]u8 = @splat(0x11);
const client_identity: Identity = .{
    .tag = 0x11112222,
    .initial_tsn = 1000,
};
const server_identity: Identity = .{
    .tag = 0x33334444,
    .initial_tsn = 5000,
};

fn testPair(allocator: std.mem.Allocator) !struct { client: Self, server: Self } {
    return .{
        .client = try Self.init(allocator, .{}, responder_secret, client_identity),
        .server = try Self.init(allocator, .{}, responder_secret, server_identity),
    };
}

/// Run the four-way handshake between two associations and leave both established.
fn handshake(client: *Self, server: *Self, now_ms: u64) !void {
    var client_out: [association.MAX_REPLY_BYTES]u8 = undefined;
    var server_out: [association.MAX_REPLY_BYTES]u8 = undefined;

    const init_packet = try client.connect(&client_out);
    const init_ack = (try server.handle(init_packet, now_ms, &server_out)).reply.?;
    const cookie_echo = (try client.handle(init_ack, now_ms, &client_out)).reply.?;
    const cookie_ack = (try server.handle(cookie_echo, now_ms, &server_out)).reply.?;

    _ = try client.handle(cookie_ack, now_ms, &client_out);
}

test "zix webrtc sctp: association handshake, each side ends up holding the other's tag" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try handshake(&pair.client, &pair.server, 1_000);

    try std.testing.expectEqual(server_identity.tag, pair.client.peer_tag);
    try std.testing.expectEqual(client_identity.tag, pair.server.peer_tag);
}

test "zix webrtc sctp: association handshake, both extension flags are announced and taken up" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try handshake(&pair.client, &pair.server, 1_000);

    try std.testing.expect(pair.client.peer_forward_tsn);
    try std.testing.expect(pair.client.peer_reconfig);
    try std.testing.expect(pair.server.peer_forward_tsn);
    try std.testing.expect(pair.server.peer_reconfig);
}

test "zix webrtc sctp: association handshake, the stream counts settle on the lesser" {
    const narrow: Config = .{
        .outbound_streams = 4,
        .inbound_streams = 4,
    };
    const wide: Config = .{
        .outbound_streams = 64,
        .inbound_streams = 64,
    };

    var client = try Self.init(std.testing.allocator, narrow, responder_secret, client_identity);
    defer client.deinit();

    var server = try Self.init(std.testing.allocator, wide, responder_secret, server_identity);
    defer server.deinit();

    try handshake(&client, &server, 1_000);

    try std.testing.expectEqual(@as(u16, 4), client.outbound_streams);
    try std.testing.expectEqual(@as(u16, 4), server.outbound_streams);
}

test "zix webrtc sctp: association data, a message crosses and is acknowledged" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try handshake(&pair.client, &pair.server, 1_000);
    try pair.client.sendMessage(0, "hello data channel", .{ .payload_protocol = 53 }, 1_000);

    var wire: [1200]u8 = undefined;
    const outbound = (try pair.client.flush(1_000, &wire)).?;

    var server_out: [1200]u8 = undefined;
    const outcome = try pair.server.handle(outbound, 1_010, &server_out);

    try std.testing.expect(outcome.delivered);

    const message = (try pair.server.nextMessage()).?;
    try std.testing.expectEqualStrings("hello data channel", message.payload);
    try std.testing.expectEqual(@as(u32, 53), message.payload_protocol);

    const report = try packet.parse(outcome.reply.?);
    try std.testing.expectEqual(chunk.Type.SACK, report.firstChunkType());
}

test "zix webrtc sctp: association data, an acknowledgement clears what was outstanding" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try handshake(&pair.client, &pair.server, 1_000);
    try pair.client.sendMessage(0, "round trip", .{}, 1_000);

    var wire: [1200]u8 = undefined;
    const outbound = (try pair.client.flush(1_000, &wire)).?;

    var server_out: [1200]u8 = undefined;
    const report = (try pair.server.handle(outbound, 1_010, &server_out)).reply.?;

    try std.testing.expect(pair.client.send.in_flight_bytes > 0);

    var client_out: [1200]u8 = undefined;
    _ = try pair.client.handle(report, 1_020, &client_out);

    try std.testing.expectEqual(@as(usize, 0), pair.client.send.in_flight_bytes);
    try std.testing.expectEqual(@as(usize, 0), pair.client.send.count());
    try std.testing.expectEqual(@as(u64, 20), pair.client.timer.smoothed_ms);
}

test "zix webrtc sctp: association data, a message larger than the path is fragmented" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try handshake(&pair.client, &pair.server, 1_000);

    const long: [3000]u8 = @splat('z');
    try pair.client.sendMessage(0, &long, .{}, 1_000);

    try std.testing.expect(pair.client.send.count() > 1);

    var wire: [1200]u8 = undefined;
    var server_out: [1200]u8 = undefined;

    while (try pair.client.flush(1_000, &wire)) |outbound| {
        _ = try pair.server.handle(outbound, 1_010, &server_out);
    }

    const message = (try pair.server.nextMessage()).?;

    try std.testing.expectEqual(@as(usize, 3000), message.payload.len);
    try std.testing.expectEqualSlices(u8, &long, message.payload);
}

test "zix webrtc sctp: association data, ordered messages come out in the order they were sent" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try handshake(&pair.client, &pair.server, 1_000);

    for ([_][]const u8{ "one", "two", "three" }) |body| {
        try pair.client.sendMessage(0, body, .{}, 1_000);
    }

    var wire: [1200]u8 = undefined;
    var server_out: [1200]u8 = undefined;

    while (try pair.client.flush(1_000, &wire)) |outbound| {
        _ = try pair.server.handle(outbound, 1_010, &server_out);
    }

    for ([_][]const u8{ "one", "two", "three" }) |expected| {
        try std.testing.expectEqualStrings(expected, (try pair.server.nextMessage()).?.payload);
    }
}

test "zix webrtc sctp: association data, each ordered message on a stream takes the next" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try handshake(&pair.client, &pair.server, 1_000);
    try pair.client.sendMessage(0, "first", .{}, 1_000);
    try pair.client.sendMessage(0, "second", .{}, 1_000);

    try std.testing.expectEqual(@as(u16, 0), pair.client.send.chunks.items[0].stream_sequence);
    try std.testing.expectEqual(@as(u16, 1), pair.client.send.chunks.items[1].stream_sequence);
}

test "zix webrtc sctp: association data, an unordered message does not consume a sequence" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try handshake(&pair.client, &pair.server, 1_000);
    try pair.client.sendMessage(0, "loose", .{ .unordered = true }, 1_000);

    // The unordered message left the counter alone, so the ordered one still gets sequence 0.
    try std.testing.expectEqual(@as(u16, 0), pair.client.next_sequence[0]);

    try pair.client.sendMessage(0, "ordered", .{}, 1_000);

    try std.testing.expectEqual(@as(u16, 1), pair.client.next_sequence[0]);
    try std.testing.expectEqual(@as(u16, 0), pair.client.send.chunks.items[1].stream_sequence);
}

test "zix webrtc sctp: association data, sending before the handshake is refused" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try std.testing.expectError(
        error.ZixWebrtc_SctpAssociation_NotEstablished,
        pair.client.sendMessage(0, "early", .{}, 1_000),
    );
}

test "zix webrtc sctp: association data, a stream outside what was negotiated is refused" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try handshake(&pair.client, &pair.server, 1_000);

    try std.testing.expectError(
        error.ZixWebrtc_SctpAssociation_ProtocolViolation,
        pair.client.sendMessage(pair.client.outbound_streams, "nowhere", .{}, 1_000),
    );
}

test "zix webrtc sctp: association data, an empty message is refused" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try handshake(&pair.client, &pair.server, 1_000);

    try std.testing.expectError(
        error.ZixWebrtc_SctpAssociation_NoUserData,
        pair.client.sendMessage(0, "", .{}, 1_000),
    );
}

test "zix webrtc sctp: association tags, a packet with the wrong verification tag is dropped" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try handshake(&pair.client, &pair.server, 1_000);
    try pair.client.sendMessage(0, "hello", .{}, 1_000);

    var wire: [1200]u8 = undefined;
    const outbound = (try pair.client.flush(1_000, &wire)).?;

    // Rewrite the tag and restamp the checksum, so only the tag check can catch it.
    var forged: [1200]u8 = undefined;
    @memcpy(forged[0..outbound.len], outbound);
    std.mem.writeInt(u32, forged[4..8], 0xBADBAD00, .big);
    try checksum.insert(forged[0..outbound.len]);

    var server_out: [1200]u8 = undefined;
    const outcome = try pair.server.handle(forged[0..outbound.len], 1_010, &server_out);

    try std.testing.expect(!outcome.delivered);
    try std.testing.expect(outcome.reply == null);
}

test "zix webrtc sctp: association heartbeat, a probe comes back with its blob unchanged" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try handshake(&pair.client, &pair.server, 1_000);

    var body: [heartbeat.PROBE_VALUE_LEN]u8 = undefined;
    const value = try heartbeat.writeProbe(&body, .{
        .nonce = 0xABCD,
        .sent_ms = 1_000,
    });

    var wire: [association.MAX_REPLY_BYTES]u8 = undefined;
    var writer = try packet.Writer.init(&wire, 5000, 5000, server_identity.tag);
    try writer.addChunk(.HEARTBEAT, 0, value);

    var server_out: [association.MAX_REPLY_BYTES]u8 = undefined;
    const answer = try packet.parse(
        (try pair.server.handle(try writer.finish(), 1_050, &server_out)).reply.?,
    );

    try std.testing.expectEqual(chunk.Type.HEARTBEAT_ACK, answer.firstChunkType());

    const probe = heartbeat.readProbe(answer.find(.HEARTBEAT_ACK).?.value).?;
    try std.testing.expectEqual(@as(u64, 0xABCD), probe.nonce);
    try std.testing.expectEqual(@as(u64, 50), probe.roundTripMs(1_050));
}

test "zix webrtc sctp: association shutdown, closing before the handshake is refused" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    var out: [association.MAX_REPLY_BYTES]u8 = undefined;

    try std.testing.expectError(
        error.ZixWebrtc_SctpAssociation_NotEstablished,
        pair.client.shutdown(&out),
    );
}

test "zix webrtc sctp: association timeout, everything outstanding is queued again" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try handshake(&pair.client, &pair.server, 1_000);
    try pair.client.sendMessage(0, "lost", .{}, 1_000);

    var wire: [1200]u8 = undefined;
    _ = try pair.client.flush(1_000, &wire);

    const before = pair.client.window.cwnd;
    pair.client.onRetransmitTimeout(3_000);

    try std.testing.expectEqual(@as(usize, 0), pair.client.send.in_flight_bytes);
    try std.testing.expect(pair.client.send.hasQueued());
    try std.testing.expect(pair.client.window.cwnd < before);
    try std.testing.expectEqual(@as(u64, 2_000), pair.client.timer.timeout_ms);
}

test "zix webrtc sctp: association flush, nothing to send gives no packet" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try handshake(&pair.client, &pair.server, 1_000);

    var wire: [1200]u8 = undefined;
    try std.testing.expect(try pair.client.flush(1_000, &wire) == null);
}

test "zix webrtc sctp: association flush, chunks are bundled up to the path maximum" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try handshake(&pair.client, &pair.server, 1_000);

    for (0..4) |_| try pair.client.sendMessage(0, "small", .{}, 1_000);

    var wire: [1200]u8 = undefined;
    const outbound = (try pair.client.flush(1_000, &wire)).?;
    const parsed = try packet.parse(outbound);

    var count: usize = 0;
    var iterator = parsed.chunks();
    while (iterator.next()) |_| count += 1;

    try std.testing.expectEqual(@as(usize, 4), count);
}

test "zix webrtc sctp: association sendReconfig, the packet carries the value" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try handshake(&pair.client, &pair.server, 1_000);

    var wire: [association.MAX_REPLY_BYTES]u8 = undefined;
    const outbound = try pair.client.sendReconfig(&.{ 0x00, 0x0D, 0x00, 0x04 }, &wire);
    const parsed = try packet.parse(outbound);
    const item = parsed.find(.RE_CONFIG) orelse return error.TestUnexpectedResult;

    try std.testing.expectEqualSlices(u8, &.{ 0x00, 0x0D, 0x00, 0x04 }, item.value);
}

test "zix webrtc sctp: association sendReconfig, an association that is not up refuses" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    var wire: [association.MAX_REPLY_BYTES]u8 = undefined;

    try std.testing.expectError(
        error.ZixWebrtc_SctpAssociation_NotEstablished,
        pair.client.sendReconfig(&.{ 0, 0, 0, 4 }, &wire),
    );
}

test "zix webrtc sctp: association sendReconfig, a peer without the extension refuses" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try handshake(&pair.client, &pair.server, 1_000);

    pair.client.peer_reconfig = false;

    var wire: [association.MAX_REPLY_BYTES]u8 = undefined;

    try std.testing.expectError(
        error.ZixWebrtc_SctpAssociation_ProtocolViolation,
        pair.client.sendReconfig(&.{ 0, 0, 0, 4 }, &wire),
    );
}

test "zix webrtc sctp: association handle, a RE-CONFIG chunk is handed up rather than answered" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try handshake(&pair.client, &pair.server, 1_000);

    var wire: [association.MAX_REPLY_BYTES]u8 = undefined;
    const outbound = try pair.client.sendReconfig(&.{ 0x00, 0x0D, 0x00, 0x04 }, &wire);

    var reply: [association.MAX_REPLY_BYTES]u8 = undefined;
    const outcome = try pair.server.handle(outbound, 1_000, &reply);

    try std.testing.expect(outcome.reply == null);
    try std.testing.expectEqualSlices(u8, &.{ 0x00, 0x0D, 0x00, 0x04 }, outcome.reconfig.?);
}

test "zix webrtc sctp: association handle, a packet with no RE-CONFIG hands nothing up" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try handshake(&pair.client, &pair.server, 1_000);

    try pair.client.sendMessage(0, "hello", .{}, 1_000);

    var wire: [1200]u8 = undefined;
    const outbound = (try pair.client.flush(1_000, &wire)).?;

    var reply: [1200]u8 = undefined;
    const outcome = try pair.server.handle(outbound, 1_000, &reply);

    try std.testing.expect(outcome.reconfig == null);
}

test "zix webrtc sctp: association resetOutboundStream, the sequence restarts at zero" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try handshake(&pair.client, &pair.server, 1_000);

    try pair.client.sendMessage(3, "one", .{}, 1_000);
    try pair.client.sendMessage(3, "two", .{}, 1_000);

    try std.testing.expectEqual(@as(u16, 2), pair.client.next_sequence[3]);

    pair.client.resetOutboundStream(3);

    try std.testing.expectEqual(@as(u16, 0), pair.client.next_sequence[3]);
}

test "zix webrtc sctp: association resetOutboundStream, ignores an unknown stream" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try handshake(&pair.client, &pair.server, 1_000);

    // Nothing to assert but that it returns, which is the point: a peer naming a stream that
    // does not exist must not reach past the table.
    pair.client.resetOutboundStream(pair.client.outbound_streams);
    pair.client.resetOutboundStream(65_535);
}

test "zix webrtc sctp: association lastAssignedTsn, it trails the next TSN by one" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try handshake(&pair.client, &pair.server, 1_000);

    try std.testing.expectEqual(client_identity.initial_tsn - 1, pair.client.lastAssignedTsn());

    try pair.client.sendMessage(0, "one", .{}, 1_000);

    try std.testing.expectEqual(client_identity.initial_tsn, pair.client.lastAssignedTsn());
}

test "zix webrtc sctp: association cumulativeTsn, it follows what has arrived" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try handshake(&pair.client, &pair.server, 1_000);

    try std.testing.expectEqual(client_identity.initial_tsn - 1, pair.server.cumulativeTsn());

    try pair.client.sendMessage(0, "one", .{}, 1_000);

    var wire: [1200]u8 = undefined;
    const outbound = (try pair.client.flush(1_000, &wire)).?;

    var reply: [1200]u8 = undefined;
    _ = try pair.server.handle(outbound, 1_000, &reply);

    try std.testing.expectEqual(client_identity.initial_tsn, pair.server.cumulativeTsn());
}

test "zix webrtc sctp: association peerInitialTsn, each side ends up holding the first TSN" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try std.testing.expectEqual(@as(u32, 0), pair.client.peerInitialTsn());

    try handshake(&pair.client, &pair.server, 1_000);

    try std.testing.expectEqual(server_identity.initial_tsn, pair.client.peerInitialTsn());
    try std.testing.expectEqual(client_identity.initial_tsn, pair.server.peerInitialTsn());
}

test "zix webrtc sctp: association supportsReconfig, both sides announce the extension" {
    var pair = try testPair(std.testing.allocator);
    defer pair.client.deinit();
    defer pair.server.deinit();

    try std.testing.expect(!pair.client.supportsReconfig());

    try handshake(&pair.client, &pair.server, 1_000);

    try std.testing.expect(pair.client.supportsReconfig());
    try std.testing.expect(pair.server.supportsReconfig());
}

