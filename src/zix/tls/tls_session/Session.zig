//! ZIX tls session
//!
//! ### file: src/zix/tls/tls_session/Session.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! One resumable TLS server session over tlz (TLS 1.3, or TLS 1.2 as a
//! fallback). Ciphertext goes in as it arrives, handshake flights and decrypted
//! plaintext come out. No socket calls.
//!
//! ### note:
//!
//! TLS 1.2 needs an ECDSA P-256 key and a context whose version range allows it.
//! The context (cert, key, ALPN, policy) is borrowed and must outlive the session.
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
const tlz = @import("tlz");
const Phase = @import("phase.zig").Phase;
const Outcome = @import("outcome.zig").Outcome;
const FeedResult = @import("FeedResult.zig");
const track_mod = @import("track.zig");
const Track = track_mod.Track;

const PssSalt = @FieldType(tlz.HandshakeOptions, "pss_salt");
const EcdsaP256 = std.crypto.sign.ecdsa.EcdsaP256Sha256;

// --------------------------------------------------------- //
// Fields:

/// The identity and the version policy, borrowed.
ctx: *const tlz.Context,

phase: Phase = .HELLO,
/// The negotiated version and its keys.
track: Track = .NONE,
/// The handshake finished. Stays set once the session closes.
established: bool = false,
/// ALPN picked h2. Valid once established.
alpn_h2: bool = false,

/// Fresh per connection (RFC 8446).
ephemeral: [32]u8 = undefined,
server_random: [32]u8 = undefined,
pss_salt: PssSalt = undefined,

/// Ciphertext waits here until at least one whole record is present.
rbuf: [tlz.MAX_RECORD_WIRE]u8 = undefined,
rlen: usize = 0,

const Self = @This();

// --------------------------------------------------------- //
// Private:

/// Server handshake flight assembly buffer.
const SERVER_FLIGHT_BUF: usize = 12 * 1024;

/// HelloRetryRequest assembly buffer.
const HELLO_RETRY_BUF: usize = 1024;

/// TLS 1.2 server ChangeCipherSpec plus Finished assembly buffer.
const SERVER_FINISHED_BUF: usize = 256;

/// One encrypted alert record.
const ENCRYPTED_ALERT_BUF: usize = 64;

/// Bytes of a record header (type, version, length).
const RECORD_HEADER_LEN: usize = 5;

/// What a TLS 1.2 record costs beyond its plaintext: header, explicit nonce,
/// tag (RFC 5288). A TLS 1.3 record costs less.
const RECORD_OVERHEAD_12: usize = RECORD_HEADER_LEN + 8 + 16;

const CONTENT_CHANGE_CIPHER_SPEC: u8 = @intFromEnum(tlz.ContentType.CHANGE_CIPHER_SPEC);
const CONTENT_ALERT: u8 = @intFromEnum(tlz.ContentType.ALERT);
const CONTENT_HANDSHAKE: u8 = @intFromEnum(tlz.ContentType.HANDSHAKE);
const CONTENT_APPLICATION_DATA: u8 = @intFromEnum(tlz.ContentType.APPLICATION_DATA);

/// What one application record turned out to be.
const Opened = union(enum) {
    PLAIN: []const u8,
    PEER_CLOSED,
    /// The record is not acceptable. Carries the alert to send, empty for none
    REFUSED: []const u8,
};

/// The error set of the TLS 1.3 handshake calls.
const HandshakeError = @typeInfo(
    @typeInfo(@TypeOf(tlz.serverHandshake)).@"fn".return_type.?,
).error_union.error_set;

fn handshakeOptions(self: *const Self) tlz.HandshakeOptions {
    return self.ctx.handshakeOptions(self.ephemeral, self.server_random, self.pss_salt);
}

/// The full length (header + payload) of the record at the front of buf.
///
/// Return:
/// - usize (the record length)
/// - null when a whole record is not buffered yet
fn recordLen(buf: []const u8) ?usize {
    if (buf.len < RECORD_HEADER_LEN) return null;

    const length = (@as(usize, buf[3]) << 8) | buf[4];
    if (buf.len < RECORD_HEADER_LEN + length) return null;

    return RECORD_HEADER_LEN + length;
}

/// Append src into destination (dest) at offset at.
///
/// Return:
/// - usize (bytes written, 0 when src does not fit)
fn appendInto(dest: []u8, at: usize, src: []const u8) usize {
    if (at + src.len > dest.len) return 0;

    @memcpy(dest[at..][0..src.len], src);

    return src.len;
}

/// Close after a refused handshake, with the alert its condition asks for.
///
/// Return:
/// - usize (bytes appended to to_send_buf, 0 when no alert is defined)
fn refuse(self: *Self, err: HandshakeError, to_send_buf: []u8, at: usize) usize {
    self.phase = .CLOSED;

    var alert: [tlz.FATAL_RECORD_LEN]u8 = undefined;
    const bytes = tlz.alertRecordForError(&alert, err) orelse return 0;

    return appendInto(to_send_buf, at, bytes);
}

/// Take over the finished TLS 1.3 server flight.
///
/// Return:
/// - usize (bytes appended to to_send_buf)
fn beginTls13(self: *Self, result: anytype, to_send_buf: []u8, at: usize) usize {
    self.track = .{ .TLS13 = result.connection };
    self.alpn_h2 = result.alpn == .H2;
    self.phase = .FINISHED;

    return appendInto(to_send_buf, at, result.to_send);
}

/// Ask the client for a key share in a group this server supports.
///
/// Return:
/// - usize (bytes appended to to_send_buf)
fn beginRetry(self: *Self, body: []const u8, to_send_buf: []u8, at: usize) usize {
    var out: [HELLO_RETRY_BUF]u8 = undefined;

    const maybe_retry = tlz.serverHelloRetry(self.handshakeOptions(), body, &out) catch |err| {
        return self.refuse(err, to_send_buf, at);
    };
    const retry = maybe_retry orelse {
        return self.refuse(error.Tlz_Connection_HandshakeFailure, to_send_buf, at);
    };

    self.track = .{ .RETRY = .{
        .transcript = retry.state.transcript,
        .group = retry.state.group,
    } };
    self.phase = .RETRY;

    return appendInto(to_send_buf, at, retry.to_send);
}

/// The ECDSA key a TLS 1.2 handshake signs with. Ed25519 and RSA are 1.3 only.
fn tls12Key(self: *const Self) ?EcdsaP256.KeyPair {
    return switch (self.ctx.signing_key) {
        .ecdsa_p256 => |key_pair| key_pair,
        else => null,
    };
}

/// Start the TLS 1.2 handshake, when the policy and the key allow it.
///
/// Return:
/// - usize (bytes appended to to_send_buf)
fn beginTls12(self: *Self, body: []const u8, to_send_buf: []u8, at: usize) usize {
    const key_pair = self.tls12Key() orelse {
        return self.refuse(error.Tlz_Connection_UnsupportedTlsVersion, to_send_buf, at);
    };
    if (!self.ctx.allowsTls12()) {
        return self.refuse(error.Tlz_Connection_UnsupportedTlsVersion, to_send_buf, at);
    }

    var out: [SERVER_FLIGHT_BUF]u8 = undefined;
    const flight = tlz.Server12.serverFlight1(.{
        .certificate_der = self.ctx.cert_der,
        .intermediates_der = self.ctx.intermediates_der,
        .signing_key = key_pair,
        .server_eph_secret = self.ephemeral,
        .server_random = self.server_random,
        .alpn_prefs = self.ctx.alpn,
    }, body, &out) catch |err| switch (err) {
        else => return self.refuse(error.Tlz_Connection_HandshakeFailure, to_send_buf, at),
    };

    self.track = .{ .TLS12_WAIT = .{ .state = flight.state } };
    self.alpn_h2 = flight.state.alpn == .H2;
    self.phase = .KEY_EXCHANGE;

    return appendInto(to_send_buf, at, flight.to_send);
}

/// Answer the first ClientHello record body: a TLS 1.3 flight, a
/// HelloRetryRequest, a TLS 1.2 flight, or a fatal alert.
///
/// Return:
/// - usize (bytes appended to to_send_buf)
fn onHello(self: *Self, body: []const u8, to_send_buf: []u8, at: usize) usize {
    if (!self.ctx.allowsTls13()) return self.beginTls12(body, to_send_buf, at);

    var flight: [SERVER_FLIGHT_BUF]u8 = undefined;
    const result = tlz.serverHandshake(self.handshakeOptions(), body, &flight) catch |err| {
        return switch (err) {
            // The client supports a common group but sent no key share for it.
            error.Tlz_Connection_HelloRetryRequestUnsupported,
            => self.beginRetry(body, to_send_buf, at),
            // No TLS 1.3 offer: the client is TLS 1.2 only.
            error.Tlz_Connection_UnsupportedTlsVersion,
            => self.beginTls12(body, to_send_buf, at),
            else => self.refuse(err, to_send_buf, at),
        };
    };

    return self.beginTls13(result, to_send_buf, at);
}

/// Answer the second ClientHello record body. Only one retry is allowed.
///
/// Return:
/// - usize (bytes appended to to_send_buf)
fn onSecondHello(self: *Self, body: []const u8, to_send_buf: []u8, at: usize) usize {
    const kept = self.track.RETRY;

    var flight: [SERVER_FLIGHT_BUF]u8 = undefined;
    const result = tlz.serverHandshakeAfterRetry(.{
        .opts = self.handshakeOptions(),
        .transcript = kept.transcript,
        .group = kept.group,
    }, body, &flight) catch |err| return self.refuse(err, to_send_buf, at);

    return self.beginTls13(result, to_send_buf, at);
}

/// Keep the TLS 1.2 ClientKeyExchange until the client Finished arrives.
///
/// Return:
/// - bool (false when the message is too large to be one)
fn onKeyExchange(self: *Self, body: []const u8) bool {
    const wait = &self.track.TLS12_WAIT;
    if (body.len > wait.key_exchange.len) return false;

    @memcpy(wait.key_exchange[0..body.len], body);
    wait.key_exchange_len = body.len;
    self.phase = .FINISHED_12;

    return true;
}

/// Check the TLS 1.2 client Finished and answer with the server one.
///
/// Return:
/// - usize (bytes appended to to_send_buf)
/// - null when the handshake failed
fn onFinished12(self: *Self, rec: []const u8, to_send_buf: []u8, at: usize) ?usize {
    const wait = &self.track.TLS12_WAIT;
    const key_exchange = wait.key_exchange[0..wait.key_exchange_len];

    var out: [SERVER_FINISHED_BUF]u8 = undefined;
    const finish = tlz.Server12.serverFinish(&wait.state, key_exchange, rec, &out) catch |err| {
        switch (err) {
            else => return null,
        }
    };

    self.track = .{ .TLS12 = finish.connection };
    self.phase = .ESTABLISHED;
    self.established = true;

    return appendInto(to_send_buf, at, finish.to_send);
}

/// Answer a KeyUpdate the client asked for, ahead of the next application record
/// (RFC 8446 4.6.3).
///
/// Note:
/// - Sealed by the writer, not by feed: a WebSocket may be written from another
///   thread, and only the writer owns the server keys.
///
/// Return:
/// - usize (bytes written to out, 0 when nothing is due)
fn answerKeyUpdate(self: *Self, out: []u8) usize {
    return switch (self.track) {
        .TLS13 => |*conn| if (conn.keyUpdateDue()) conn.keyUpdate(out).len else 0,
        .NONE,
        .RETRY,
        .TLS12_WAIT,
        .TLS12,
        => 0,
    };
}

/// Seal one application record with the negotiated version.
fn sealRecord(self: *Self, plaintext: []const u8, out: []u8) []const u8 {
    return switch (self.track) {
        .TLS13 => |*conn| conn.writeAppData(plaintext, out),
        .TLS12 => |*conn| conn.writeAppData(plaintext, out),
        .NONE,
        .RETRY,
        .TLS12_WAIT,
        => out[0..0],
    };
}

/// Decrypt one application record.
///
/// Return:
/// - Opened (slices point into plain_buf and alert_buf)
fn openRecord(
    self: *Self,
    rec: []const u8,
    plain_buf: []u8,
    alert_buf: *[ENCRYPTED_ALERT_BUF]u8,
) Opened {
    switch (self.track) {
        .TLS13 => |*conn| {
            const plain = conn.readAppData(rec, plain_buf) catch |err| return switch (err) {
                error.Tlz_ServerConnection_PeerClosed => .PEER_CLOSED,
                // Any other post-handshake message, a renegotiation try (RFC 8446 5.1).
                error.Tlz_ServerConnection_UnexpectedMessage,
                => .{ .REFUSED = conn.encryptedAlert(.UNEXPECTED_MESSAGE, alert_buf) },
                else => .{ .REFUSED = &.{} },
            };

            return .{ .PLAIN = plain };
        },
        .TLS12 => |*conn| {
            const plain = conn.readAppData(rec, plain_buf) catch |err| return switch (err) {
                else => .{ .REFUSED = &.{} },
            };

            return .{ .PLAIN = plain };
        },
        .NONE,
        .RETRY,
        .TLS12_WAIT,
        => return .{ .REFUSED = &.{} },
    }
}

// --------------------------------------------------------- //
// Public:

/// Start a session for a freshly accepted connection.
///
/// Param:
/// io - std.Io (the CSPRNG for the per-connection randoms)
/// ctx - *const tlz.Context (borrowed, must outlive the session)
///
/// Return:
/// - Self
pub fn init(io: std.Io, ctx: *const tlz.Context) Self {
    var self: Self = .{ .ctx = ctx };
    io.random(&self.ephemeral);
    io.random(&self.server_random);
    io.random(&self.pss_salt);

    return self;
}

/// The most bytes plaintext_len bytes take once sealed, whichever version the
/// session negotiated.
///
/// Note:
/// - tlz.sealedLen counts TLS 1.3 records. A TLS 1.2 record is larger, so a
///   buffer sized with it cannot hold a full TLS 1.2 record.
/// - One KeyUpdate record is counted in, it may go ahead of the data.
///
/// Return:
/// - usize
pub fn sealedLen(plaintext_len: usize) usize {
    const records = @max(1, (plaintext_len + tlz.MAX_PLAINTEXT - 1) / tlz.MAX_PLAINTEXT);

    return tlz.Connection.KEY_UPDATE_RECORD_LEN + plaintext_len + records * RECORD_OVERHEAD_12;
}

/// Whether ALPN selected h2. Only meaningful once established.
pub fn alpnIsH2(self: *const Self) bool {
    return self.alpn_h2;
}

/// Ciphertext bytes this session can take in one feed.
///
/// Note:
/// - The reassembly buffer holds one record. A caller that reads into a wider
///   buffer must size its read by this, or a busy socket hands over two records
///   at once and feed closes the connection.
/// - 0 means a record larger than the buffer is being reassembled, which
///   cannot complete.
///
/// Return:
/// - usize (bytes feed accepts right now)
pub fn readRoom(self: *const Self) usize {
    return self.rbuf.len - self.rlen;
}

/// Feed received ciphertext. Drains every complete record now buffered: drives
/// the handshake, then decrypts application data.
///
/// Note:
/// - Never hand this more than readRoom() bytes. Past that the session closes,
///   because dropping part of the input would desynchronize the record stream.
///
/// Param:
/// input - []const u8 (ciphertext as received)
/// to_send_buf - []u8 (collects handshake flights and alerts)
/// plain_buf - []u8 (collects decrypted plaintext)
///
/// Return:
/// - FeedResult (slices point into to_send_buf and plain_buf)
pub fn feed(self: *Self, input: []const u8, to_send_buf: []u8, plain_buf: []u8) FeedResult {
    if (self.phase == .CLOSED) return .{ .outcome = .CLOSE };

    if (input.len > self.rbuf.len - self.rlen) {
        self.phase = .CLOSED;

        return .{ .outcome = .CLOSE };
    }

    @memcpy(self.rbuf[self.rlen..][0..input.len], input);
    self.rlen += input.len;

    var to_send_len: usize = 0;
    var plain_len: usize = 0;
    var outcome: Outcome = .OK;
    var off: usize = 0;

    while (recordLen(self.rbuf[off..self.rlen])) |rec_len| {
        const rec = self.rbuf[off .. off + rec_len];
        const content_type = rec[0];
        const body = rec[RECORD_HEADER_LEN..];

        switch (self.phase) {
            .HELLO => {
                if (content_type != CONTENT_HANDSHAKE) {
                    outcome = .CLOSE;
                    break;
                }

                to_send_len += self.onHello(body, to_send_buf, to_send_len);
                if (self.phase == .CLOSED) {
                    outcome = .CLOSE;
                    break;
                }
            },
            .RETRY => {
                // Compatibility mode sends one before the second hello (RFC 8446 D.4).
                if (content_type == CONTENT_CHANGE_CIPHER_SPEC) {
                    off += rec_len;
                    continue;
                }
                if (content_type != CONTENT_HANDSHAKE) {
                    outcome = .CLOSE;
                    break;
                }

                to_send_len += self.onSecondHello(body, to_send_buf, to_send_len);
                if (self.phase == .CLOSED) {
                    outcome = .CLOSE;
                    break;
                }
            },
            .FINISHED => {
                if (content_type == CONTENT_CHANGE_CIPHER_SPEC) {
                    off += rec_len;
                    continue;
                }
                if (content_type != CONTENT_APPLICATION_DATA) {
                    outcome = .CLOSE;
                    break;
                }

                self.track.TLS13.verifyClientFinished(rec) catch |err| switch (err) {
                    else => {
                        outcome = .CLOSE;
                        break;
                    },
                };
                self.phase = .ESTABLISHED;
                self.established = true;
                outcome = .ESTABLISHED;
            },
            .KEY_EXCHANGE => {
                if (content_type != CONTENT_HANDSHAKE or !self.onKeyExchange(body)) {
                    outcome = .CLOSE;
                    break;
                }
            },
            .FINISHED_12 => {
                if (content_type == CONTENT_CHANGE_CIPHER_SPEC) {
                    off += rec_len;
                    continue;
                }
                if (content_type != CONTENT_HANDSHAKE) {
                    outcome = .CLOSE;
                    break;
                }

                to_send_len += self.onFinished12(rec, to_send_buf, to_send_len) orelse {
                    outcome = .CLOSE;
                    break;
                };
                outcome = .ESTABLISHED;
            },
            .ESTABLISHED => {
                // A TLS 1.2 alert shows its type, a TLS 1.3 one is inside the record.
                if (content_type == CONTENT_ALERT) {
                    outcome = .PEER_CLOSED;
                    break;
                }
                if (content_type != CONTENT_APPLICATION_DATA) {
                    outcome = .CLOSE;
                    break;
                }

                var alert_buf: [ENCRYPTED_ALERT_BUF]u8 = undefined;
                switch (self.openRecord(rec, plain_buf[plain_len..], &alert_buf)) {
                    .PLAIN => |plain| plain_len += plain.len,
                    .PEER_CLOSED => {
                        outcome = .PEER_CLOSED;
                        break;
                    },
                    .REFUSED => |alert| {
                        to_send_len += appendInto(to_send_buf, to_send_len, alert);
                        outcome = .CLOSE;
                        break;
                    },
                }
            },
            .CLOSED => break,
        }

        off += rec_len;
    }

    // Drop the consumed records, keep a partial record tail for the next feed.
    if (off > 0 and off <= self.rlen) {
        std.mem.copyForwards(u8, self.rbuf[0 .. self.rlen - off], self.rbuf[off..self.rlen]);
        self.rlen -= off;
    }

    if (outcome == .CLOSE or outcome == .PEER_CLOSED) self.phase = .CLOSED;

    return .{
        .to_send = to_send_buf[0..to_send_len],
        .plaintext = plain_buf[0..plain_len],
        .outcome = outcome,
    };
}

/// Encrypt response plaintext into one or more application_data records.
///
/// Note:
/// - A record carries at most tlz.MAX_PLAINTEXT bytes, so a longer response is
///   split. Size out with sealedLen.
/// - All or nothing: an out too small for every record seals nothing, because a
///   peer reads a truncated body as a complete one.
///
/// Param:
/// plaintext - []const u8 (whole response bytes, any length)
/// out - []u8 (must hold sealedLen(plaintext.len) bytes)
///
/// Return:
/// - []const u8 (every sealed record, back to back)
/// - empty when out cannot hold them all
pub fn encrypt(self: *Self, plaintext: []const u8, out: []u8) []const u8 {
    if (out.len < sealedLen(plaintext.len)) return out[0..0];

    var rest = plaintext;
    var written = self.answerKeyUpdate(out);

    while (true) {
        const take = @min(rest.len, tlz.MAX_PLAINTEXT);
        const sealed = self.sealRecord(rest[0..take], out[written..]);
        if (sealed.len == 0) return out[0..0];

        written += sealed.len;
        rest = rest[take..];

        if (rest.len == 0) break;
    }

    return out[0..written];
}

/// Gather form of encrypt: seal a staged prefix and a source tail as one
/// application_data record. TLS 1.3 seals it without copying the tail first.
///
/// Note:
/// - ONE record, so prefix.len + tail.len must be at most tlz.MAX_PLAINTEXT.
///   Use encrypt for a payload that has to be split.
///
/// Return:
/// - []const u8 (the sealed record, after a KeyUpdate when one is due)
/// - empty when the two slices exceed one record or out cannot hold it
pub fn encrypt2(self: *Self, prefix: []const u8, tail: []const u8, out: []u8) []const u8 {
    switch (self.track) {
        .TLS13 => |*conn| {
            // A record that cannot follow the KeyUpdate must not let it out alone.
            const total = prefix.len + tail.len;
            const fits = total <= tlz.MAX_PLAINTEXT and out.len >= sealedLen(total);
            const ahead = if (fits) self.answerKeyUpdate(out) else 0;
            const sealed = conn.writeAppData2(prefix, tail, out[ahead..]);
            if (sealed.len == 0) return out[0..0];

            return out[0 .. ahead + sealed.len];
        },
        .TLS12 => |*conn| {
            const plain_len = prefix.len + tail.len;
            if (plain_len > tlz.MAX_PLAINTEXT) return out[0..0];

            var plain: [tlz.MAX_PLAINTEXT]u8 = undefined;
            @memcpy(plain[0..prefix.len], prefix);
            @memcpy(plain[prefix.len..][0..tail.len], tail);

            return conn.writeAppData(plain[0..plain_len], out);
        },
        .NONE,
        .RETRY,
        .TLS12_WAIT,
        => return out[0..0],
    }
}

/// The close_notify alert record, sent before closing a healthy connection.
pub fn closeNotify(self: *Self, out: []u8) []const u8 {
    return switch (self.track) {
        .TLS13 => |*conn| conn.closeNotify(out),
        .TLS12 => |*conn| conn.closeNotify(out),
        .NONE,
        .RETRY,
        .TLS12_WAIT,
        => out[0..0],
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const CERT_PATH = "examples/certs/ecdsa_p256_cert.pem";
const KEY_PATH = "examples/certs/ecdsa_p256_key.pem";

const TestPair = struct {
    session: Self,
    client_conn: tlz.Client.ClientConnection,
};

/// The TLS 1.2 form of TestPair.
const TestPair12 = struct {
    session: Self,
    client_conn: tlz.Client12.ClientConnection,
};

/// 32 zero bytes in hex.
const ZERO_32_HEX = "0000000000000000000000000000000000000000000000000000000000000000";

/// A TLS 1.3 ClientHello that supports X25519 and secp256r1 and sends no key
/// share, which asks for a HelloRetryRequest.
const HELLO_WITHOUT_SHARE_HEX =
    "0100004a0303" ++ ZERO_32_HEX ++ "0000021301" ++ "0100" ++ "001f" ++
    "002b0003020304" ++ "000d000400020403" ++ "000a00060004001d0017" ++ "003300020000";

/// The same ClientHello with room for an X25519 key share at the end.
const HELLO_WITH_SHARE_HEX =
    "0100006e0303" ++ ZERO_32_HEX ++ "0000021301" ++ "0100" ++ "0043" ++
    "002b0003020304" ++ "000d000400020403" ++ "000a00060004001d0017" ++
    "003300260024001d0020" ++ ZERO_32_HEX;

fn testContext() !tlz.Context {
    return tlz.Context.init(std.testing.allocator, std.testing.io, .{
        .cert_path = CERT_PATH,
        .key_path = KEY_PATH,
        .alpn = &.{.H2},
    });
}

/// A context limited to one version, on both ends of its range.
fn versionContext(version: @FieldType(tlz.Context, "min_version")) !tlz.Context {
    return tlz.Context.init(std.testing.allocator, std.testing.io, .{
        .cert_path = CERT_PATH,
        .key_path = KEY_PATH,
        .min_version = version,
        .max_version = version,
    });
}

/// Feed a TLS 1.2 ClientHello and return what the session answered.
fn feedHello12(
    session: *Self,
    state: *tlz.Client12.State,
    to_send: []u8,
    plain: []u8,
) FeedResult {
    var hello_buf: [256]u8 = undefined;
    const started = tlz.Client12.start(.{
        .client_random = @splat(0x11),
        .ephemeral_secret = @splat(0x42),
    }, &hello_buf);
    state.* = started.state;

    var hello_rec: [300]u8 = undefined;
    const record = wrapRecord(CONTENT_HANDSHAKE, started.client_hello, &hello_rec);

    return session.feed(record, to_send, plain);
}

/// Drive a session to ESTABLISHED over TLS 1.2 and hand back both ends.
fn establishedPair12(ctx: *const tlz.Context) !TestPair12 {
    var session = Self.init(std.testing.io, ctx);

    var to_send: [16 * 1024]u8 = undefined;
    var plain: [4096]u8 = undefined;
    var state: tlz.Client12.State = undefined;
    const flight = feedHello12(&session, &state, &to_send, &plain);

    var client_buf: [256]u8 = undefined;
    const finished = try tlz.Client12.finish(&state, flight.to_send, &client_buf);
    const done = session.feed(finished.to_send, &to_send, &plain);
    try std.testing.expectEqual(Outcome.ESTABLISHED, done.outcome);

    // ChangeCipherSpec first, then the server Finished record.
    var client_conn = finished.connection;
    const ccs_len = recordLen(done.to_send).?;
    try client_conn.verifyServerFinished(
        done.to_send[ccs_len..],
        finished.expected_server_finished,
    );

    return .{
        .session = session,
        .client_conn = client_conn,
    };
}

/// Decode a hex ClientHello and wrap it as a handshake record.
fn hexHello(hex: []const u8, share: ?[32]u8, out: []u8) ![]const u8 {
    var hello_buf: [256]u8 = undefined;
    const hello = try std.fmt.hexToBytes(&hello_buf, hex);
    if (share) |public| @memcpy(hello[hello.len - public.len ..], &public);

    return wrapRecord(CONTENT_HANDSHAKE, hello, out);
}

/// Wrap a payload as a record of content_type into out.
fn wrapRecord(content_type: u8, payload: []const u8, out: []u8) []const u8 {
    out[0] = content_type;
    out[1] = 0x03;
    out[2] = 0x03;
    std.mem.writeInt(u16, out[3..5], @intCast(payload.len), .big);
    @memcpy(out[RECORD_HEADER_LEN..][0..payload.len], payload);

    return out[0 .. RECORD_HEADER_LEN + payload.len];
}

fn startClient(hello_buf: []u8) !tlz.Client.StartResult {
    return tlz.Client.start(.{
        .client_random = @splat(0x11),
        .ephemeral_secret = @splat(0x42),
        .alpn = &.{.H2},
    }, hello_buf);
}

/// Drive a session to ESTABLISHED and hand back both ends.
fn establishedPair(ctx: *const tlz.Context) !TestPair {
    var session = Self.init(std.testing.io, ctx);

    var hello_buf: [512]u8 = undefined;
    const started = try startClient(&hello_buf);
    var state = started.state;

    var hello_rec: [600]u8 = undefined;
    const hello_record = wrapRecord(CONTENT_HANDSHAKE, started.client_hello, &hello_rec);

    var to_send: [16 * 1024]u8 = undefined;
    var plain: [4096]u8 = undefined;
    const flight = session.feed(hello_record, &to_send, &plain);

    var fin_buf: [256]u8 = undefined;
    const finished = try tlz.Client.finish(&state, flight.to_send, &fin_buf);
    _ = session.feed(finished.client_finished, &to_send, &plain);

    return .{
        .session = session,
        .client_conn = finished.connection,
    };
}

/// Feed a KeyUpdate asking for one back, sealed as the client seals it.
fn feedKeyUpdate(pair: *TestPair) FeedResult {
    const Aes128Gcm = std.crypto.aead.aes_gcm.Aes128Gcm;
    const inner = [_]u8{ 24, 0, 0, 1, 1, CONTENT_HANDSHAKE };
    const sealed_len = inner.len + Aes128Gcm.tag_length;

    var nonce = pair.client_conn.client_app_iv;
    nonce[nonce.len - 1] ^= @intCast(pair.client_conn.client_seq);

    var rec: [RECORD_HEADER_LEN + sealed_len]u8 = undefined;
    rec[0..RECORD_HEADER_LEN].* = .{ CONTENT_APPLICATION_DATA, 0x03, 0x03, 0, sealed_len };
    Aes128Gcm.encrypt(
        rec[RECORD_HEADER_LEN..][0..inner.len],
        rec[RECORD_HEADER_LEN + inner.len ..][0..Aes128Gcm.tag_length],
        &inner,
        rec[0..RECORD_HEADER_LEN],
        nonce,
        pair.client_conn.client_app_key,
    );

    var to_send: [64]u8 = undefined;
    var plain: [64]u8 = undefined;

    return pair.session.feed(&rec, &to_send, &plain);
}

test "zix tls: Session, drives a full 1.3 handshake" {
    var ctx = try testContext();
    defer ctx.deinit();

    var session = Self.init(std.testing.io, &ctx);

    var hello_buf: [512]u8 = undefined;
    const started = try startClient(&hello_buf);
    var state = started.state;

    var hello_rec: [600]u8 = undefined;
    const hello_record = wrapRecord(CONTENT_HANDSHAKE, started.client_hello, &hello_rec);

    var to_send: [16 * 1024]u8 = undefined;
    var plain: [4096]u8 = undefined;
    const flight = session.feed(hello_record, &to_send, &plain);

    try std.testing.expectEqual(Outcome.OK, flight.outcome);
    try std.testing.expect(flight.to_send.len > 0);
    try std.testing.expectEqual(Phase.FINISHED, session.phase);

    var fin_buf: [256]u8 = undefined;
    const finished = try tlz.Client.finish(&state, flight.to_send, &fin_buf);
    const done = session.feed(finished.client_finished, &to_send, &plain);

    try std.testing.expectEqual(Outcome.ESTABLISHED, done.outcome);
    try std.testing.expect(session.alpnIsH2());
}

test "zix tls: Session, decrypts client application data" {
    var ctx = try testContext();
    defer ctx.deinit();

    var pair = try establishedPair(&ctx);

    var c2s_buf: [256]u8 = undefined;
    const c2s = pair.client_conn.writeAppData("ping from client", &c2s_buf);

    var to_send: [1024]u8 = undefined;
    var plain: [1024]u8 = undefined;
    const result = pair.session.feed(c2s, &to_send, &plain);

    try std.testing.expectEqual(Outcome.OK, result.outcome);
    try std.testing.expectEqualStrings("ping from client", result.plaintext);
}

test "zix tls: Session, encrypt reaches the client" {
    var ctx = try testContext();
    defer ctx.deinit();

    var pair = try establishedPair(&ctx);

    var sealed: [256]u8 = undefined;
    const wire = pair.session.encrypt("small", &sealed);

    try std.testing.expectEqual(tlz.sealedLen("small".len), wire.len);

    var plain_buf: [256]u8 = undefined;
    const opened = try pair.client_conn.readAppData(wire, &plain_buf);

    try std.testing.expectEqualStrings("small", opened);
}

test "zix tls: Session, a KeyUpdate keeps the session open" {
    var ctx = try testContext();
    defer ctx.deinit();
    var pair = try establishedPair(&ctx);

    const result = feedKeyUpdate(&pair);

    try std.testing.expectEqual(Outcome.OK, result.outcome);
    try std.testing.expectEqual(@as(usize, 0), result.plaintext.len);
    try std.testing.expect(pair.session.track.TLS13.keyUpdateDue());
}

test "zix tls: Session, encrypt answers a KeyUpdate ahead of the data" {
    var ctx = try testContext();
    defer ctx.deinit();
    var pair = try establishedPair(&ctx);
    _ = feedKeyUpdate(&pair);

    var sealed: [256]u8 = undefined;
    const wire = pair.session.encrypt("small", &sealed);

    const update_len = tlz.Connection.KEY_UPDATE_RECORD_LEN;
    try std.testing.expectEqual(update_len, recordLen(wire).?);
    try std.testing.expectEqual(update_len + tlz.sealedLen("small".len), wire.len);
    try std.testing.expect(!pair.session.track.TLS13.keyUpdateDue());
}

test "zix tls: Session, encrypt2 without room keeps the KeyUpdate due" {
    var ctx = try testContext();
    defer ctx.deinit();
    var pair = try establishedPair(&ctx);
    _ = feedKeyUpdate(&pair);

    var tight: [16]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), pair.session.encrypt2("he", "ad", &tight).len);
    try std.testing.expect(pair.session.track.TLS13.keyUpdateDue());

    var sealed: [256]u8 = undefined;
    const wire = pair.session.encrypt2("he", "ad", &sealed);
    const update_len = tlz.Connection.KEY_UPDATE_RECORD_LEN;
    try std.testing.expectEqual(update_len + tlz.sealedLen("head".len), wire.len);
}

test "zix tls: Session, encrypt splits a response past one record" {
    var ctx = try testContext();
    defer ctx.deinit();

    var pair = try establishedPair(&ctx);

    const body_len = tlz.MAX_PLAINTEXT * 3 + 1234;
    const body = try std.testing.allocator.alloc(u8, body_len);
    defer std.testing.allocator.free(body);
    for (body, 0..) |*byte, index| byte.* = @intCast(index % 251);

    const sealed = try std.testing.allocator.alloc(u8, sealedLen(body_len));
    defer std.testing.allocator.free(sealed);

    const wire = pair.session.encrypt(body, sealed);
    try std.testing.expectEqual(tlz.sealedLen(body_len), wire.len);

    const reassembled = try std.testing.allocator.alloc(u8, body_len);
    defer std.testing.allocator.free(reassembled);

    var offset: usize = 0;
    var filled: usize = 0;
    var records: usize = 0;
    var plain_buf: [tlz.MAX_PLAINTEXT + 1]u8 = undefined;
    while (offset < wire.len) {
        const one_len = recordLen(wire[offset..]).?;
        const opened = try pair.client_conn.readAppData(wire[offset..][0..one_len], &plain_buf);
        @memcpy(reassembled[filled..][0..opened.len], opened);
        filled += opened.len;
        records += 1;
        offset += one_len;
    }

    try std.testing.expectEqual(@as(usize, 4), records);
    try std.testing.expectEqualSlices(u8, body, reassembled[0..filled]);
}

test "zix tls: Session, encrypt seals nothing when out is one byte short" {
    var ctx = try testContext();
    defer ctx.deinit();

    var pair = try establishedPair(&ctx);

    const body_len = tlz.MAX_PLAINTEXT * 2;
    const body = try std.testing.allocator.alloc(u8, body_len);
    defer std.testing.allocator.free(body);
    @memset(body, 'z');

    const tight = try std.testing.allocator.alloc(u8, sealedLen(body_len) - 1);
    defer std.testing.allocator.free(tight);

    try std.testing.expectEqual(@as(usize, 0), pair.session.encrypt(body, tight).len);
}

test "zix tls: Session, holds a fragmented record until it completes" {
    var ctx = try testContext();
    defer ctx.deinit();

    var session = Self.init(std.testing.io, &ctx);

    var hello_buf: [512]u8 = undefined;
    const started = try startClient(&hello_buf);

    var hello_rec: [600]u8 = undefined;
    const hello_record = wrapRecord(CONTENT_HANDSHAKE, started.client_hello, &hello_rec);

    var to_send: [16 * 1024]u8 = undefined;
    var plain: [4096]u8 = undefined;

    const partial = session.feed(hello_record[0 .. hello_record.len - 1], &to_send, &plain);
    try std.testing.expectEqual(@as(usize, 0), partial.to_send.len);
    try std.testing.expectEqual(Phase.HELLO, session.phase);

    const rest = session.feed(hello_record[hello_record.len - 1 ..], &to_send, &plain);
    try std.testing.expect(rest.to_send.len > 0);
    try std.testing.expectEqual(Phase.FINISHED, session.phase);
}

test "zix tls: Session, non-handshake first record closes" {
    var ctx = try testContext();
    defer ctx.deinit();

    var session = Self.init(std.testing.io, &ctx);

    var rec_buf: [16]u8 = undefined;
    const rec = wrapRecord(CONTENT_APPLICATION_DATA, "x", &rec_buf);

    var to_send: [64]u8 = undefined;
    var plain: [64]u8 = undefined;
    const result = session.feed(rec, &to_send, &plain);

    try std.testing.expectEqual(Outcome.CLOSE, result.outcome);
    try std.testing.expectEqual(Phase.CLOSED, session.phase);
}

test "zix tls: Session, malformed ClientHello sends a fatal alert" {
    var ctx = try testContext();
    defer ctx.deinit();

    var session = Self.init(std.testing.io, &ctx);

    var rec_buf: [16]u8 = undefined;
    const rec = wrapRecord(CONTENT_HANDSHAKE, "\x01\x00\x00\x01\x00", &rec_buf);

    var to_send: [64]u8 = undefined;
    var plain: [64]u8 = undefined;
    const result = session.feed(rec, &to_send, &plain);

    try std.testing.expectEqual(Outcome.CLOSE, result.outcome);
    try std.testing.expectEqual(tlz.FATAL_RECORD_LEN, result.to_send.len);
}

test "zix tls: Session, input past readRoom closes" {
    var ctx = try testContext();
    defer ctx.deinit();

    var session = Self.init(std.testing.io, &ctx);

    const big = try std.testing.allocator.alloc(u8, session.readRoom() + 1);
    defer std.testing.allocator.free(big);
    @memset(big, 0);

    var to_send: [64]u8 = undefined;
    var plain: [64]u8 = undefined;
    const result = session.feed(big, &to_send, &plain);

    try std.testing.expectEqual(Outcome.CLOSE, result.outcome);
}

test "zix tls: Session, closed session keeps answering CLOSE" {
    var ctx = try testContext();
    defer ctx.deinit();

    var session = Self.init(std.testing.io, &ctx);
    session.phase = .CLOSED;

    var to_send: [64]u8 = undefined;
    var plain: [64]u8 = undefined;
    const result = session.feed("", &to_send, &plain);

    try std.testing.expectEqual(Outcome.CLOSE, result.outcome);
}

test "zix tls: Session, readRoom shrinks with a buffered partial record" {
    var ctx = try testContext();
    defer ctx.deinit();

    var session = Self.init(std.testing.io, &ctx);
    const full = session.readRoom();

    var to_send: [64]u8 = undefined;
    var plain: [64]u8 = undefined;
    _ = session.feed("\x16\x03", &to_send, &plain);

    try std.testing.expectEqual(full - 2, session.readRoom());
}

test "zix tls: Session, drives a full 1.2 handshake" {
    var ctx = try testContext();
    defer ctx.deinit();

    const pair = try establishedPair12(&ctx);

    try std.testing.expectEqual(Phase.ESTABLISHED, pair.session.phase);
    try std.testing.expect(pair.session.track == .TLS12);
    try std.testing.expect(pair.session.established);
}

test "zix tls: Session, decrypts 1.2 client application data" {
    var ctx = try testContext();
    defer ctx.deinit();

    var pair = try establishedPair12(&ctx);

    var c2s_buf: [256]u8 = undefined;
    const c2s = pair.client_conn.writeAppData("ping over 1.2", &c2s_buf);

    var to_send: [1024]u8 = undefined;
    var plain: [1024]u8 = undefined;
    const result = pair.session.feed(c2s, &to_send, &plain);

    try std.testing.expectEqual(Outcome.OK, result.outcome);
    try std.testing.expectEqualStrings("ping over 1.2", result.plaintext);
}

test "zix tls: Session, encrypt fills whole 1.2 records inside sealedLen" {
    var ctx = try testContext();
    defer ctx.deinit();

    var pair = try establishedPair12(&ctx);

    const body_len = tlz.MAX_PLAINTEXT * 2 + 100;
    const body = try std.testing.allocator.alloc(u8, body_len);
    defer std.testing.allocator.free(body);
    for (body, 0..) |*byte, index| byte.* = @intCast(index % 251);

    const sealed = try std.testing.allocator.alloc(u8, sealedLen(body_len));
    defer std.testing.allocator.free(sealed);

    const wire = pair.session.encrypt(body, sealed);
    const update_len = tlz.Connection.KEY_UPDATE_RECORD_LEN;
    try std.testing.expectEqual(sealedLen(body_len) - update_len, wire.len);

    var plain_buf: [tlz.MAX_PLAINTEXT]u8 = undefined;
    var offset: usize = 0;
    var filled: usize = 0;
    while (offset < wire.len) {
        const one_len = recordLen(wire[offset..]).?;
        const opened = try pair.client_conn.readAppData(wire[offset..][0..one_len], &plain_buf);

        try std.testing.expectEqualSlices(u8, body[filled..][0..opened.len], opened);
        filled += opened.len;
        offset += one_len;
    }

    try std.testing.expectEqual(body_len, filled);
}

test "zix tls: Session, encrypt2 seals a full 1.2 record" {
    var ctx = try testContext();
    defer ctx.deinit();

    var pair = try establishedPair12(&ctx);

    const tail: [tlz.MAX_PLAINTEXT - 4]u8 = @splat('t');
    var sealed: [sealedLen(tlz.MAX_PLAINTEXT)]u8 = undefined;
    const wire = pair.session.encrypt2("head", &tail, &sealed);

    var plain_buf: [tlz.MAX_PLAINTEXT]u8 = undefined;
    const opened = try pair.client_conn.readAppData(wire, &plain_buf);

    try std.testing.expectEqual(@as(usize, tlz.MAX_PLAINTEXT), opened.len);
    try std.testing.expectEqualStrings("headt", opened[0..5]);
}

test "zix tls: Session, encrypt2 past one record seals nothing over 1.2" {
    var ctx = try testContext();
    defer ctx.deinit();

    var pair = try establishedPair12(&ctx);

    const tail: [tlz.MAX_PLAINTEXT]u8 = @splat('t');
    var sealed: [sealedLen(tlz.MAX_PLAINTEXT) * 2]u8 = undefined;

    try std.testing.expectEqual(@as(usize, 0), pair.session.encrypt2("h", &tail, &sealed).len);
}

test "zix tls: Session, a 1.2 alert is PEER_CLOSED" {
    var ctx = try testContext();
    defer ctx.deinit();

    var pair = try establishedPair12(&ctx);

    var alert_buf: [64]u8 = undefined;
    const alert = pair.client_conn.closeNotify(&alert_buf);

    var to_send: [64]u8 = undefined;
    var plain: [64]u8 = undefined;
    const result = pair.session.feed(alert, &to_send, &plain);

    try std.testing.expectEqual(Outcome.PEER_CLOSED, result.outcome);
    try std.testing.expectEqual(Phase.CLOSED, pair.session.phase);
}

test "zix tls: Session, a 1.2 client under a 1.3 floor gets protocol_version" {
    var ctx = try versionContext(.TLS_1_3);
    defer ctx.deinit();

    var session = Self.init(std.testing.io, &ctx);

    var to_send: [16 * 1024]u8 = undefined;
    var plain: [64]u8 = undefined;
    var state: tlz.Client12.State = undefined;
    const result = feedHello12(&session, &state, &to_send, &plain);

    try std.testing.expectEqual(Outcome.CLOSE, result.outcome);
    try std.testing.expectEqualStrings("\x15\x03\x03\x00\x02\x02\x46", result.to_send);
}

test "zix tls: Session, a 1.2 cap answers a 1.3 client with 1.2" {
    var ctx = try versionContext(.TLS_1_2);
    defer ctx.deinit();

    var session = Self.init(std.testing.io, &ctx);

    var hello_buf: [512]u8 = undefined;
    const started = try startClient(&hello_buf);
    var hello_rec: [600]u8 = undefined;
    const hello_record = wrapRecord(CONTENT_HANDSHAKE, started.client_hello, &hello_rec);

    var to_send: [16 * 1024]u8 = undefined;
    var plain: [64]u8 = undefined;
    const flight = session.feed(hello_record, &to_send, &plain);

    try std.testing.expectEqual(Outcome.OK, flight.outcome);
    try std.testing.expectEqual(Phase.KEY_EXCHANGE, session.phase);
}

test "zix tls: Session, a 1.2 key exchange past its limit closes" {
    var ctx = try testContext();
    defer ctx.deinit();

    var session = Self.init(std.testing.io, &ctx);

    var to_send: [16 * 1024]u8 = undefined;
    var plain: [64]u8 = undefined;
    var state: tlz.Client12.State = undefined;
    _ = feedHello12(&session, &state, &to_send, &plain);

    const body: [track_mod.KEY_EXCHANGE_SIZE + 1]u8 = @splat(0x10);
    var rec_buf: [body.len + RECORD_HEADER_LEN]u8 = undefined;
    const result = session.feed(
        wrapRecord(CONTENT_HANDSHAKE, &body, &rec_buf),
        &to_send,
        &plain,
    );

    try std.testing.expectEqual(Outcome.CLOSE, result.outcome);
}

test "zix tls: Session, a hello without a key share gets a retry request" {
    var ctx = try testContext();
    defer ctx.deinit();

    var session = Self.init(std.testing.io, &ctx);

    var rec_buf: [300]u8 = undefined;
    const hello = try hexHello(HELLO_WITHOUT_SHARE_HEX, null, &rec_buf);

    var to_send: [16 * 1024]u8 = undefined;
    var plain: [64]u8 = undefined;
    const result = session.feed(hello, &to_send, &plain);

    try std.testing.expectEqual(Outcome.OK, result.outcome);
    try std.testing.expectEqual(CONTENT_HANDSHAKE, result.to_send[0]);
    try std.testing.expectEqual(Phase.RETRY, session.phase);
}

test "zix tls: Session, the second hello after a ChangeCipherSpec gets the server flight" {
    var ctx = try testContext();
    defer ctx.deinit();

    var session = Self.init(std.testing.io, &ctx);

    var rec_buf: [300]u8 = undefined;
    var to_send: [16 * 1024]u8 = undefined;
    var plain: [64]u8 = undefined;
    const first = try hexHello(HELLO_WITHOUT_SHARE_HEX, null, &rec_buf);
    _ = session.feed(first, &to_send, &plain);

    _ = session.feed("\x14\x03\x03\x00\x01\x01", &to_send, &plain);
    try std.testing.expectEqual(Phase.RETRY, session.phase);

    const public = std.crypto.dh.X25519.recoverPublicKey(@splat(0x42));
    const second = try hexHello(HELLO_WITH_SHARE_HEX, public, &rec_buf);
    const result = session.feed(second, &to_send, &plain);

    try std.testing.expectEqual(Outcome.OK, result.outcome);
    try std.testing.expect(result.to_send.len > 0);
    try std.testing.expectEqual(Phase.FINISHED, session.phase);
}

test "zix tls: Session, a second hello without a key share is refused" {
    var ctx = try testContext();
    defer ctx.deinit();

    var session = Self.init(std.testing.io, &ctx);

    var rec_buf: [300]u8 = undefined;
    const hello = try hexHello(HELLO_WITHOUT_SHARE_HEX, null, &rec_buf);

    var to_send: [16 * 1024]u8 = undefined;
    var plain: [64]u8 = undefined;
    _ = session.feed(hello, &to_send, &plain);
    const result = session.feed(hello, &to_send, &plain);

    try std.testing.expectEqual(Outcome.CLOSE, result.outcome);
    try std.testing.expectEqual(tlz.FATAL_RECORD_LEN, result.to_send.len);
}

test "zix tls: Session, close_notify keeps the plaintext before it" {
    var ctx = try testContext();
    defer ctx.deinit();

    var pair = try establishedPair(&ctx);

    var wire: [256]u8 = undefined;
    const data = pair.client_conn.writeAppData("last words", &wire);
    const alert = pair.client_conn.closeNotify(wire[data.len..]);

    var to_send: [64]u8 = undefined;
    var plain: [256]u8 = undefined;
    const result = pair.session.feed(wire[0 .. data.len + alert.len], &to_send, &plain);

    try std.testing.expectEqual(Outcome.PEER_CLOSED, result.outcome);
    try std.testing.expectEqualStrings("last words", result.plaintext);
}

test "zix tls: Session, sealedLen of nothing is still one record" {
    const update_len = tlz.Connection.KEY_UPDATE_RECORD_LEN;
    try std.testing.expectEqual(update_len + RECORD_OVERHEAD_12, sealedLen(0));
}

test "zix tls: Session, sealedLen covers a TLS 1.3 record" {
    try std.testing.expect(sealedLen(100) >= tlz.sealedLen(100));
}

test "zix tls: Session, stays smaller than one signing key copy" {
    const without_buffer = @sizeOf(Self) - tlz.MAX_RECORD_WIRE;

    try std.testing.expect(without_buffer < @sizeOf(tlz.SigningKey));
}

