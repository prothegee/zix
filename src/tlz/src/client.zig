//! TLZ client
//!
//! ### file: src/tlz/src/client.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! TLS 1.3 client handshake (RFC 8446), sans-I/O, in two phases: `start` builds the
//! ClientHello, `finish` reads the server flight and returns the client Finished
//! plus a ClientConnection.
//!
//! ### note:
//!
//! Offers X25519 only, with an ECDSA P-256, Ed25519, or RSA server certificate.
//! `finish` checks the server CertificateVerify and Finished. Chain and host name
//! trust is the caller's step through `FinishResult.verifyServerCert`.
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
const Reader = @import("wire/Reader.zig");
const Writer = @import("wire/Writer.zig");
const record = @import("record.zig");
const handshake = @import("handshake.zig");
const key_schedule = @import("key_schedule.zig");
const cert_list = @import("crypto/cert_list.zig");
const certificate = @import("crypto/certificate.zig");
const der_guard = @import("crypto/der_guard.zig");
const std_rsa_verify = @import("crypto/std_rsa_verify.zig");
const Transcript = @import("key_schedule/Transcript.zig");
const ServerHelloParsed = @import("client/ServerHelloParsed.zig");
const Alpn = @import("alpn.zig").Alpn;
const HandshakeType = @import("handshake/handshake_type.zig").HandshakeType;
const ExtensionType = @import("extension_type.zig").ExtensionType;
const SignatureScheme = @import("signature_scheme.zig").SignatureScheme;
const NamedGroup = @import("named_group.zig").NamedGroup;
const CipherSuite = @import("cipher_suite.zig").CipherSuite;
const binding_mod = @import("binding.zig");
const Binding = binding_mod.Binding;
const OpensslConnection = @import("openssl/Connection.zig");
const openssl_client = @import("openssl/client.zig");

const X25519 = std.crypto.dh.X25519;
const EcdsaP256 = std.crypto.sign.ecdsa.EcdsaP256Sha256;
const Ed25519 = std.crypto.sign.Ed25519;
const StdRsa = std.crypto.Certificate.rsa;
const Sha256 = std.crypto.hash.sha2.Sha256;
const Secret = key_schedule.Secret;
const HASH_LENGTH = key_schedule.HASH_LENGTH;

// --------------------------------------------------------- //
// Private:

/// Decrypt buffer for the encrypted server flight: the longest chain the tlz server
/// sends, plus the other messages.
const SERVER_FLIGHT_BUF: usize = 10 * 1024;

/// Record content types the server flight carries.
const CONTENT_TYPE_CCS: u8 = 20;
const CONTENT_TYPE_HANDSHAKE: u8 = 22;
const CONTENT_TYPE_APPLICATION_DATA: u8 = 23;

/// The longest DNS name in text form, without the trailing dot (RFC 1035 2.3.4).
const MAX_HOST_LEN: usize = 253;

/// The host_name entry type of server_name (RFC 6066 3).
const SERVER_NAME_TYPE_HOST_NAME: u8 = 0;

/// What the server may sign with. rsa_pkcs1_sha256 covers signatures inside
/// certificates only, never the CertificateVerify (RFC 8446 4.2.3).
const SIGNATURE_SCHEMES = [_]u16{
    @intFromEnum(SignatureScheme.ECDSA_SECP256R1_SHA256),
    @intFromEnum(SignatureScheme.ED25519),
    @intFromEnum(SignatureScheme.RSA_PSS_RSAE_SHA256),
    @intFromEnum(SignatureScheme.RSA_PKCS1_SHA256),
};

/// The RSA key sizes accepted, in bytes: 2048, 3072, and 4096 bits.
const RSA_MODULUS_LENGTHS = [_]usize{ 256, 384, 512 };

/// The bytes of a ClientHello without server_name and ALPN.
const CLIENT_HELLO_BASE_LEN: usize = 118;

/// The bytes server_name adds around the host name.
const SERVER_NAME_OVERHEAD: usize = 9;

/// The bytes ALPN adds around its protocol list.
const ALPN_OVERHEAD: usize = 6;

/// The finish path: this module's own errors plus the reader and the record layer.
const Inner = Error || Reader.Error || record.Error;

fn innerError(err: Inner) Error {
    @branchHint(.cold);

    return switch (err) {
        error.Tlz_WireReader_Truncated => Error.Tlz_Client_Truncated,
        error.Tlz_Record_Overflow => Error.Tlz_Client_RecordOverflow,
        error.Tlz_Record_BadMac => Error.Tlz_Client_BadRecordMac,
        error.Tlz_Record_Decode => Error.Tlz_Client_Decode,
        error.Tlz_Record_OutputTooSmall => Error.Tlz_Client_OutputTooSmall,
        error.Tlz_Client_UnexpectedRecord,
        error.Tlz_Client_NotServerHello,
        error.Tlz_Client_NoServerKeyShare,
        error.Tlz_Client_BadKeyShare,
        error.Tlz_Client_ServerFinishedMismatch,
        error.Tlz_Client_CertificateTooLarge,
        error.Tlz_Client_CertificateMalformed,
        error.Tlz_Client_UnsupportedSignatureScheme,
        error.Tlz_Client_SignatureFailed,
        error.Tlz_Client_Truncated,
        error.Tlz_Client_RecordOverflow,
        error.Tlz_Client_BadRecordMac,
        error.Tlz_Client_Decode,
        error.Tlz_Client_OutputTooSmall,
        error.Tlz_Client_ContextCreateFailed,
        error.Tlz_Client_PathTooLong,
        error.Tlz_Client_CaLoadFailed,
        error.Tlz_Client_VersionSetFailed,
        error.Tlz_Client_HostMissing,
        error.Tlz_Client_HostTooLong,
        error.Tlz_Client_HostSetFailed,
        error.Tlz_Client_AlpnTooLong,
        error.Tlz_Client_AlpnSetFailed,
        error.Tlz_Client_SslCreateFailed,
        error.Tlz_Client_BioCreateFailed,
        error.Tlz_Client_BioWriteFailed,
        error.Tlz_Client_InputTooLarge,
        error.Tlz_Client_HandshakeFailed,
        error.Tlz_Client_PeerVerifyFailed,
        error.Tlz_Client_NoProtocolNegotiated,
        error.Tlz_Client_PeerClosed,
        error.Tlz_Client_ReadFailed,
        error.Tlz_Client_WriteFailed,
        error.Tlz_Client_ShutdownFailed,
        => |own| own,
    };
}

/// Read one record header of the wanted type and return its body.
fn readRecord(reader: *Reader, content_type: u8) Inner![]const u8 {
    if (try reader.readU8() != content_type) return Error.Tlz_Client_UnexpectedRecord;

    _ = try reader.readU16();
    const len = try reader.readU16();

    return reader.readBytes(len);
}

/// The end-entity certificate DER out of a TLS 1.3 Certificate body (RFC 8446 4.4.2).
fn leafCertDer(cert_msg: []const u8) Inner![]const u8 {
    var reader: Reader = .{ .buf = cert_msg };
    const context_len = try reader.readU8();
    _ = try reader.readBytes(context_len);
    _ = try reader.readU24();

    const cert_len = try reader.readU24();

    return reader.readBytes(cert_len);
}

/// Copy every certificate of a TLS 1.3 Certificate body into `result`. The decrypted
/// flight they come from is a stack buffer that dies with `finish`.
fn keepServerChain(result: *FinishResult, cert_msg: []const u8) Inner!void {
    var reader: Reader = .{ .buf = cert_msg };
    _ = try reader.readBytes(try reader.readU8());
    var entries: Reader = .{ .buf = try reader.readBytes(try reader.readU24()) };

    while (entries.remaining() > 0) {
        const cert_der = try entries.readBytes(try entries.readU24());
        _ = try entries.readBytes(try entries.readU16());

        // Kept back to back, so each one must end where its DER says it does
        var der_end: usize = 0;
        _ = cert_list.next(cert_der, &der_end);
        if (cert_der.len == 0 or der_end != cert_der.len) {
            return Error.Tlz_Client_CertificateMalformed;
        }

        const kept = result.server_chain_len;
        if (cert_der.len > result.server_chain.len - kept) {
            return Error.Tlz_Client_CertificateTooLarge;
        }

        @memcpy(result.server_chain[kept..][0..cert_der.len], cert_der);
        result.server_chain_len += cert_der.len;
        if (kept == 0) result.server_cert_len = cert_der.len;
    }
}

fn selectedAlpnInner(ee_msg: []const u8) Reader.Error!?Alpn {
    var reader: Reader = .{ .buf = ee_msg };
    const exts_len = try reader.readU16();
    var exts: Reader = .{ .buf = try reader.readBytes(exts_len) };

    while (exts.remaining() >= 4) {
        const ext_type = try exts.readU16();
        const ext_len = try exts.readU16();
        const ext_data = try exts.readBytes(ext_len);
        const alpn_type = @intFromEnum(ExtensionType.APPLICATION_LAYER_PROTOCOL_NEGOTIATION);
        if (ext_type != alpn_type) continue;

        var alpn_reader: Reader = .{ .buf = ext_data };
        _ = try alpn_reader.readU16();
        const name_len = try alpn_reader.readU8();
        const name = try alpn_reader.readBytes(name_len);

        for (std.enums.values(Alpn)) |candidate| {
            if (std.mem.eql(u8, name, candidate.token())) return candidate;
        }

        return null;
    }

    return null;
}

/// The one ALPN protocol the server selected in EncryptedExtensions (RFC 7301).
///
/// Return:
/// - Alpn
/// - null when none was selected or the extension is malformed
fn parseSelectedAlpn(ee_msg: []const u8) ?Alpn {
    return selectedAlpnInner(ee_msg) catch |err| switch (err) {
        error.Tlz_WireReader_Truncated => null,
    };
}

fn writeU16List(writer: *Writer, ext_type: ExtensionType, values: []const u16) void {
    writer.writeU16(@intFromEnum(ext_type));
    writer.writeU16(@intCast(2 + values.len * 2));
    writer.writeU16(@intCast(values.len * 2));

    for (values) |value| writer.writeU16(value);
}

/// Whether `host` is an IPv4 or IPv6 address, which server_name must not carry.
fn isIpLiteral(host: []const u8) bool {
    // No DNS name has a colon, every IPv6 address does
    if (std.mem.findScalar(u8, host, ':') != null) return true;

    _ = std.Io.net.Ip4Address.parse(host, 0) catch |err| switch (err) {
        else => return false,
    };

    return true;
}

/// The host name to put in server_name, without its trailing dot (RFC 6066 3).
///
/// Return:
/// - []const u8
/// - null when no name was given or it is an IP address
/// - Error.Tlz_Client_HostMissing or HostTooLong on a bad name
fn sniHost(server_name: ?[]const u8) Error!?[]const u8 {
    const given = server_name orelse return null;
    const host = if (std.mem.endsWith(u8, given, ".")) given[0 .. given.len - 1] else given;

    if (host.len == 0) return Error.Tlz_Client_HostMissing;
    if (host.len > MAX_HOST_LEN) return Error.Tlz_Client_HostTooLong;

    return if (isIpLiteral(host)) null else host;
}

/// The byte length `buildClientHello` writes.
fn clientHelloLen(host: ?[]const u8, alpn: []const Alpn) usize {
    var len = CLIENT_HELLO_BASE_LEN;
    if (host) |name| len += SERVER_NAME_OVERHEAD + name.len;
    if (alpn.len > 0) len += ALPN_OVERHEAD;

    for (alpn) |protocol| len += 1 + protocol.token().len;

    return len;
}

fn writeServerName(writer: *Writer, host: []const u8) void {
    writer.writeU16(@intFromEnum(ExtensionType.SERVER_NAME));
    const ext = writer.placeU16();
    const list = writer.placeU16();
    writer.writeU8(SERVER_NAME_TYPE_HOST_NAME);
    const name = writer.placeU16();
    writer.writeBytes(host);
    writer.patchU16(name);
    writer.patchU16(list);
    writer.patchU16(ext);
}

fn buildClientHello(
    out: []u8,
    client_random: [32]u8,
    client_public: [32]u8,
    host: ?[]const u8,
    alpn: []const Alpn,
) []const u8 {
    var writer: Writer = .{ .buf = out };
    writer.writeU8(@intFromEnum(HandshakeType.CLIENT_HELLO));
    const header = writer.placeU24();
    writer.writeU16(handshake.VERSION_TLS_1_2);
    writer.writeBytes(&client_random);
    writer.writeU8(0);
    writer.writeU16(2);
    writer.writeU16(@intFromEnum(CipherSuite.AES_128_GCM_SHA256));
    writer.writeU8(1);
    writer.writeU8(0);

    const exts = writer.placeU16();

    if (host) |name| writeServerName(&writer, name);

    writer.writeU16(@intFromEnum(ExtensionType.SUPPORTED_VERSIONS));
    writer.writeU16(3);
    writer.writeU8(2);
    writer.writeU16(handshake.VERSION_TLS_1_3);

    writeU16List(&writer, .SIGNATURE_ALGORITHMS, &SIGNATURE_SCHEMES);
    writeU16List(&writer, .SUPPORTED_GROUPS, &.{@intFromEnum(NamedGroup.X25519)});

    writer.writeU16(@intFromEnum(ExtensionType.KEY_SHARE));
    const ks_ext = writer.placeU16();
    const ks_list = writer.placeU16();
    writer.writeU16(@intFromEnum(NamedGroup.X25519));
    const key_exchange = writer.placeU16();
    writer.writeBytes(&client_public);
    writer.patchU16(key_exchange);
    writer.patchU16(ks_list);
    writer.patchU16(ks_ext);

    if (alpn.len > 0) {
        writer.writeU16(@intFromEnum(ExtensionType.APPLICATION_LAYER_PROTOCOL_NEGOTIATION));
        const alpn_ext = writer.placeU16();
        const alpn_list = writer.placeU16();
        for (alpn) |protocol| {
            const token = protocol.token();
            writer.writeU8(@intCast(token.len));
            writer.writeBytes(token);
        }

        writer.patchU16(alpn_list);
        writer.patchU16(alpn_ext);
    }

    writer.patchU16(exts);
    writer.patchU24(header);

    return writer.slice();
}

fn verifyEcdsa(public_raw: []const u8, sig_bytes: []const u8, content: []const u8) Error!void {
    const public_key = EcdsaP256.PublicKey.fromSec1(public_raw) catch |err| switch (err) {
        else => return Error.Tlz_Client_CertificateMalformed,
    };
    const signature = EcdsaP256.Signature.fromDer(sig_bytes) catch |err| switch (err) {
        else => return Error.Tlz_Client_SignatureFailed,
    };

    signature.verify(content, public_key) catch |err| switch (err) {
        else => return Error.Tlz_Client_SignatureFailed,
    };
}

fn verifyEd25519(public_raw: []const u8, sig_bytes: []const u8, content: []const u8) Error!void {
    if (sig_bytes.len != Ed25519.Signature.encoded_length) {
        return Error.Tlz_Client_SignatureFailed;
    }

    if (public_raw.len != 32) return Error.Tlz_Client_UnsupportedSignatureScheme;

    const public_bytes = public_raw[0..32].*;
    const public_key = Ed25519.PublicKey.fromBytes(public_bytes) catch |err| switch (err) {
        else => return Error.Tlz_Client_CertificateMalformed,
    };
    const signature = Ed25519.Signature.fromBytes(sig_bytes[0..64].*);

    signature.verify(content, public_key) catch |err| switch (err) {
        else => return Error.Tlz_Client_SignatureFailed,
    };
}

/// Check an rsa_pss_rsae_sha256 signature. `public_raw` is the DER RSAPublicKey, one
/// `der_guard` accepted.
fn verifyRsa(public_raw: []const u8, sig_bytes: []const u8, content: []const u8) Error!void {
    const components = StdRsa.PublicKey.parseDer(public_raw) catch |err| switch (err) {
        else => return Error.Tlz_Client_CertificateMalformed,
    };
    const modulus = components.modulus;

    inline for (RSA_MODULUS_LENGTHS) |modulus_len| {
        if (modulus.len == modulus_len) {
            // std asserts that the key fills its last byte, so a key a few bits short
            // must stop here
            if (modulus[0] & 0x80 == 0) return Error.Tlz_Client_CertificateMalformed;
            if (sig_bytes.len != modulus_len) return Error.Tlz_Client_SignatureFailed;

            const exponent = components.exponent;
            const public_key = StdRsa.PublicKey.fromBytes(exponent, modulus) catch |err| {
                return switch (err) {
                    error.CertificatePublicKeyInvalid => Error.Tlz_Client_CertificateMalformed,
                };
            };

            std_rsa_verify.verifyPss(
                modulus_len,
                sig_bytes[0..modulus_len],
                content,
                public_key,
                Sha256,
            ) catch |err| return switch (err) {
                error.Tlz_StdRsaVerify_InvalidSignature,
                error.Tlz_StdRsaVerify_MessageTooLong,
                => Error.Tlz_Client_SignatureFailed,
            };

            return;
        }
    }

    return Error.Tlz_Client_UnsupportedSignatureScheme;
}

/// Check the server CertificateVerify (RFC 8446 4.4.3) against the leaf key. Accepts
/// the schemes the ClientHello offers for it.
fn verifyCertificateVerify(
    cert_msg: []const u8,
    certverify_msg: []const u8,
    transcript_hash: Secret,
) Inner!void {
    const cert_der = try leafCertDer(cert_msg);

    var reader: Reader = .{ .buf = certverify_msg };
    const scheme = try reader.readU16();
    const sig_len = try reader.readU16();
    const sig_bytes = try reader.readBytes(sig_len);

    const cert: std.crypto.Certificate = .{
        .buffer = cert_der,
        .index = 0,
    };
    if (!der_guard.isSafeCertificate(cert_der)) return Error.Tlz_Client_CertificateMalformed;

    const parsed = cert.parse() catch |err| switch (err) {
        else => return Error.Tlz_Client_CertificateMalformed,
    };

    var content_buf: [256]u8 = undefined;
    const content = certificate.certificateVerifyContent(&content_buf, transcript_hash);

    if (scheme == @intFromEnum(SignatureScheme.ECDSA_SECP256R1_SHA256)) {
        return verifyEcdsa(parsed.pubKey(), sig_bytes, content);
    }

    if (scheme == @intFromEnum(SignatureScheme.ED25519)) {
        return verifyEd25519(parsed.pubKey(), sig_bytes, content);
    }

    if (scheme == @intFromEnum(SignatureScheme.RSA_PSS_RSAE_SHA256)) {
        // `der_guard` checks the key shape for this algorithm only
        if (parsed.pub_key_algo != .rsaEncryption) return Error.Tlz_Client_SignatureFailed;

        return verifyRsa(parsed.pubKey(), sig_bytes, content);
    }

    return Error.Tlz_Client_UnsupportedSignatureScheme;
}

fn parseServerHello(sh_msg: []const u8) Inner!ServerHelloParsed {
    var reader: Reader = .{ .buf = sh_msg };
    if (try reader.readU8() != @intFromEnum(HandshakeType.SERVER_HELLO)) {
        return Error.Tlz_Client_NotServerHello;
    }

    _ = try reader.readU24();
    _ = try reader.readU16();

    var out: ServerHelloParsed = undefined;
    @memcpy(&out.server_random, try reader.readBytes(32));

    const sid_len = try reader.readU8();
    _ = try reader.readBytes(sid_len);
    _ = try reader.readU16();
    _ = try reader.readU8();

    const ext_len = try reader.readU16();
    var exts: Reader = .{ .buf = try reader.readBytes(ext_len) };
    while (exts.remaining() >= 4) {
        const ext_type = try exts.readU16();
        const ext_data = try exts.readBytes(try exts.readU16());
        if (ext_type != @intFromEnum(ExtensionType.KEY_SHARE)) continue;

        var key_share: Reader = .{ .buf = ext_data };
        _ = try key_share.readU16();
        const share = try key_share.readBytes(try key_share.readU16());
        if (share.len != out.server_public.len) return Error.Tlz_Client_BadKeyShare;

        @memcpy(&out.server_public, share);

        return out;
    }

    return Error.Tlz_Client_NoServerKeyShare;
}

/// The messages of the decrypted server flight, plus the transcript snapshots the
/// CertificateVerify and Finished checks need.
const FlightMessages = struct {
    ee_msg: []const u8 = &.{},
    cert_msg: []const u8 = &.{},
    certverify_msg: []const u8 = &.{},
    finished_vd: []const u8 = &.{},
    through_cert: Secret = undefined,
    before_finished: Transcript,
};

/// Fold each inner message into the transcript and keep the ones `finish` checks.
fn walkFlight(transcript: *Transcript, flight: []const u8) Inner!FlightMessages {
    var messages: FlightMessages = .{
        .before_finished = transcript.*,
    };

    var reader: Reader = .{ .buf = flight };
    while (reader.remaining() >= 4) {
        const msg_start = reader.pos;
        const msg_type = try reader.readU8();
        const msg_body = try reader.readBytes(try reader.readU24());

        switch (msg_type) {
            @intFromEnum(HandshakeType.ENCRYPTED_EXTENSIONS) => messages.ee_msg = msg_body,
            @intFromEnum(HandshakeType.CERTIFICATE) => messages.cert_msg = msg_body,
            @intFromEnum(HandshakeType.CERTIFICATE_VERIFY) => messages.certverify_msg = msg_body,
            @intFromEnum(HandshakeType.FINISHED) => {
                messages.before_finished = transcript.*;
                messages.finished_vd = msg_body;
            },
            else => {},
        }

        transcript.update(flight[msg_start..reader.pos]);

        // The CertificateVerify content is the hash through the Certificate
        if (msg_type == @intFromEnum(HandshakeType.CERTIFICATE)) {
            messages.through_cert = transcript.current();
        }
    }

    return messages;
}

/// Whether the decrypted messages reach a whole Finished, the last of the flight.
fn hasFinished(flight: []const u8) bool {
    var rest = flight;
    while (rest.len >= 4) {
        const len = 4 + @as(usize, std.mem.readInt(u24, rest[1..4], .big));
        if (len > rest.len) return false;
        if (rest[0] == @intFromEnum(HandshakeType.FINISHED)) return true;

        rest = rest[len..];
    }

    return false;
}

/// Decrypt records until the server Finished. A server may split the flight over
/// any number of records, and the ChangeCipherSpec is optional (RFC 8446 5.1, D.4).
///
/// Return:
/// - []const u8 (the messages back to back, a view into `out`)
/// - error.Tlz_WireReader_Truncated when more records must come
fn openFlight(
    reader: *Reader,
    out: []u8,
    key: [record.KEY_LENGTH]u8,
    iv: [record.IV_LENGTH]u8,
) Inner![]const u8 {
    var len: usize = 0;
    var sequence: u64 = 0;
    while (!hasFinished(out[0..len])) {
        const record_pos = reader.pos;
        const content_type = try reader.readU8();
        _ = try reader.readU16();
        _ = try reader.readBytes(try reader.readU16());

        if (content_type == CONTENT_TYPE_CCS) continue;
        if (content_type != CONTENT_TYPE_APPLICATION_DATA) {
            return Error.Tlz_Client_UnexpectedRecord;
        }

        const rec = reader.buf[record_pos..reader.pos];
        const opened = try record.deprotect(out[len..], rec, key, iv, sequence);
        if (opened.inner_type != .HANDSHAKE) return Error.Tlz_Client_UnexpectedRecord;

        sequence += 1;
        len += opened.data.len;
    }

    return out[0..len];
}

/// Inside a whole message a short read is malformed, not a flight still arriving.
fn malformed(err: Inner) Inner {
    @branchHint(.cold);

    return switch (err) {
        error.Tlz_WireReader_Truncated => Error.Tlz_Client_Decode,
        else => |other| other,
    };
}

fn finishInner(state: *State, server_flight: []const u8, out: []u8) Inner!FinishResult {
    var reader: Reader = .{ .buf = server_flight };
    // Kept apart from `state`, so a flight cut short can be tried again.
    var transcript = state.transcript;

    const sh_msg = try readRecord(&reader, CONTENT_TYPE_HANDSHAKE);
    const server_hello = parseServerHello(sh_msg) catch |err| return malformed(err);
    transcript.update(sh_msg);

    // Handshake key schedule from the transcript through ServerHello, as the server runs it
    const secret = state.ephemeral_secret;
    const server_public = server_hello.server_public;
    const ecdhe = X25519.scalarmult(secret, server_public) catch |err| switch (err) {
        else => return Error.Tlz_Client_BadKeyShare,
    };

    const zero = std.mem.zeroes(Secret);
    const empty_hash = Transcript.init().current();
    const early = key_schedule.HkdfSha256.extract(&zero, &zero);
    const derived = key_schedule.deriveSecret(early, "derived", empty_hash);
    const handshake_secret = key_schedule.HkdfSha256.extract(&derived, &ecdhe);

    const ch_sh = transcript.current();
    const server_hs_traffic = key_schedule.deriveSecret(handshake_secret, "s hs traffic", ch_sh);
    const client_hs_traffic = key_schedule.deriveSecret(handshake_secret, "c hs traffic", ch_sh);

    var server_hs_key: [record.KEY_LENGTH]u8 = undefined;
    var server_hs_iv: [record.IV_LENGTH]u8 = undefined;
    var client_hs_key: [record.KEY_LENGTH]u8 = undefined;
    var client_hs_iv: [record.IV_LENGTH]u8 = undefined;
    key_schedule.expandLabel(&server_hs_key, server_hs_traffic, "key", "");
    key_schedule.expandLabel(&server_hs_iv, server_hs_traffic, "iv", "");
    key_schedule.expandLabel(&client_hs_key, client_hs_traffic, "key", "");
    key_schedule.expandLabel(&client_hs_iv, client_hs_traffic, "iv", "");

    var flight_plain: [SERVER_FLIGHT_BUF]u8 = undefined;
    const flight = try openFlight(&reader, &flight_plain, server_hs_key, server_hs_iv);
    const messages = walkFlight(&transcript, flight) catch |err| return malformed(err);

    // The peer signed the transcript with the leaf key (RFC 8446 4.4.3)
    verifyCertificateVerify(
        messages.cert_msg,
        messages.certverify_msg,
        messages.through_cert,
    ) catch |err| return malformed(err);

    const server_finished_key = certificate.finishedKey(server_hs_traffic);
    const expected = certificate.finishedVerifyData(
        server_finished_key,
        messages.before_finished.current(),
    );
    if (!std.mem.eql(u8, messages.finished_vd, &expected)) {
        return Error.Tlz_Client_ServerFinishedMismatch;
    }

    // Application key schedule from the transcript through the server Finished
    const full = transcript.current();
    const derived_master = key_schedule.deriveSecret(handshake_secret, "derived", empty_hash);
    const master = key_schedule.HkdfSha256.extract(&derived_master, &zero);
    const server_ap = key_schedule.deriveSecret(master, "s ap traffic", full);
    const client_ap = key_schedule.deriveSecret(master, "c ap traffic", full);

    var conn: ClientConnection = .{
        .client_app_key = undefined,
        .client_app_iv = undefined,
        .server_app_key = undefined,
        .server_app_iv = undefined,
    };
    key_schedule.expandLabel(&conn.server_app_key, server_ap, "key", "");
    key_schedule.expandLabel(&conn.server_app_iv, server_ap, "iv", "");
    key_schedule.expandLabel(&conn.client_app_key, client_ap, "key", "");
    key_schedule.expandLabel(&conn.client_app_iv, client_ap, "iv", "");

    // The client Finished, encrypted under the client handshake key at sequence 0
    var finished_buf: [4 + HASH_LENGTH]u8 = undefined;
    const client_finished_key = certificate.finishedKey(client_hs_traffic);
    const finished_msg = certificate.buildFinished(&finished_buf, client_finished_key, full);
    const client_finished = record.protect(
        out,
        finished_msg,
        .HANDSHAKE,
        client_hs_key,
        client_hs_iv,
        0,
    );

    var result: FinishResult = .{
        .client_finished = client_finished,
        .connection = conn,
        .alpn = parseSelectedAlpn(messages.ee_msg),
    };
    keepServerChain(&result, messages.cert_msg) catch |err| return malformed(err);
    state.transcript = transcript;

    return result;
}

/// Map an error from the OpenSSL client into this module's set.
fn opensslError(err: openssl_client.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.Tlz_OpensslClient_ContextCreateFailed => Error.Tlz_Client_ContextCreateFailed,
        error.Tlz_OpensslClient_PathTooLong => Error.Tlz_Client_PathTooLong,
        error.Tlz_OpensslClient_CaLoadFailed => Error.Tlz_Client_CaLoadFailed,
        error.Tlz_OpensslClient_VersionSetFailed => Error.Tlz_Client_VersionSetFailed,
        error.Tlz_OpensslClient_HostMissing => Error.Tlz_Client_HostMissing,
        error.Tlz_OpensslClient_HostTooLong => Error.Tlz_Client_HostTooLong,
        error.Tlz_OpensslClient_HostSetFailed => Error.Tlz_Client_HostSetFailed,
        error.Tlz_OpensslClient_AlpnTooLong => Error.Tlz_Client_AlpnTooLong,
        error.Tlz_OpensslClient_AlpnSetFailed => Error.Tlz_Client_AlpnSetFailed,
        error.Tlz_OpensslClient_SslCreateFailed => Error.Tlz_Client_SslCreateFailed,
        error.Tlz_OpensslClient_BioCreateFailed => Error.Tlz_Client_BioCreateFailed,
        error.Tlz_OpensslClient_BioWriteFailed => Error.Tlz_Client_BioWriteFailed,
        error.Tlz_OpensslClient_InputTooLarge => Error.Tlz_Client_InputTooLarge,
        error.Tlz_OpensslClient_HandshakeFailed => Error.Tlz_Client_HandshakeFailed,
        error.Tlz_OpensslClient_PeerVerifyFailed => Error.Tlz_Client_PeerVerifyFailed,
        error.Tlz_OpensslClient_NoProtocolNegotiated => {
            return Error.Tlz_Client_NoProtocolNegotiated;
        },
        error.Tlz_OpensslClient_PeerClosed => Error.Tlz_Client_PeerClosed,
        error.Tlz_OpensslClient_ReadFailed => Error.Tlz_Client_ReadFailed,
        error.Tlz_OpensslClient_WriteFailed => Error.Tlz_Client_WriteFailed,
        error.Tlz_OpensslClient_ShutdownFailed => Error.Tlz_Client_ShutdownFailed,
    };
}

// --------------------------------------------------------- //
// Public:

pub const HandshakeOptions = @import("client/HandshakeOptions.zig");
pub const State = @import("client/State.zig");
pub const StartResult = @import("client/StartResult.zig");
pub const FinishResult = @import("client/FinishResult.zig");
pub const ClientConnection = @import("client/ClientConnection.zig");

pub const Error = error{
    Tlz_Client_UnexpectedRecord,
    Tlz_Client_NotServerHello,
    Tlz_Client_NoServerKeyShare,
    Tlz_Client_BadKeyShare,
    Tlz_Client_ServerFinishedMismatch,
    Tlz_Client_CertificateTooLarge,
    Tlz_Client_CertificateMalformed,
    Tlz_Client_UnsupportedSignatureScheme,
    Tlz_Client_SignatureFailed,
    Tlz_Client_Truncated,
    Tlz_Client_RecordOverflow,
    Tlz_Client_BadRecordMac,
    Tlz_Client_Decode,
    Tlz_Client_OutputTooSmall,
    Tlz_Client_ContextCreateFailed,
    Tlz_Client_PathTooLong,
    Tlz_Client_CaLoadFailed,
    Tlz_Client_VersionSetFailed,
    Tlz_Client_HostMissing,
    Tlz_Client_HostTooLong,
    Tlz_Client_HostSetFailed,
    Tlz_Client_AlpnTooLong,
    Tlz_Client_AlpnSetFailed,
    Tlz_Client_SslCreateFailed,
    Tlz_Client_BioCreateFailed,
    Tlz_Client_BioWriteFailed,
    Tlz_Client_InputTooLarge,
    Tlz_Client_HandshakeFailed,
    Tlz_Client_PeerVerifyFailed,
    Tlz_Client_NoProtocolNegotiated,
    Tlz_Client_PeerClosed,
    Tlz_Client_ReadFailed,
    Tlz_Client_WriteFailed,
    Tlz_Client_ShutdownFailed,
};

/// The largest server end-entity certificate DER `finish` keeps.
pub const MAX_SERVER_CERT_DER = FinishResult.MAX_SERVER_CERT_DER;

/// The most certificate bytes `finish` keeps, the end-entity plus its intermediates.
pub const MAX_SERVER_CHAIN_DER = FinishResult.MAX_SERVER_CHAIN_DER;

/// Phase 1: build the ClientHello and start the transcript.
///
/// Usage:
/// ```zig
/// const started = try tlz.Client.start(.{
///     .client_random = client_random,
///     .ephemeral_secret = ephemeral_secret,
///     .server_name = "example.com",
///     .alpn = &.{.H2},
/// }, &hello_buf);
/// var state = started.state;
///
/// // send started.client_hello in a handshake record, then read server records until
/// // finish no longer returns Tlz_Client_Truncated
///
/// var finished = try tlz.Client.finish(&state, server_flight, &finished_buf);
/// try finished.verifyServerCert(anchor_der, "example.com", now_sec);
/// ```
///
/// Param:
/// opts - HandshakeOptions (randoms, server name, and ALPN offer)
/// out - []u8 (where the ClientHello is written, 512 bytes fit every offer)
///
/// Return:
/// - StartResult (`client_hello` is a view into `out`)
/// - Error.Tlz_Client_HostMissing or HostTooLong on a bad server name
/// - Error.Tlz_Client_OutputTooSmall when the ClientHello does not fit `out`
pub fn start(opts: HandshakeOptions, out: []u8) Error!StartResult {
    const host = try sniHost(opts.server_name);
    if (clientHelloLen(host, opts.alpn) > out.len) return Error.Tlz_Client_OutputTooSmall;

    const client_hello = buildClientHello(
        out,
        opts.client_random,
        X25519.recoverPublicKey(opts.ephemeral_secret),
        host,
        opts.alpn,
    );

    var state: State = .{
        .ephemeral_secret = opts.ephemeral_secret,
        .transcript = .init(),
    };
    state.transcript.update(client_hello);

    return .{
        .client_hello = client_hello,
        .state = state,
    };
}

/// Phase 2: read the server flight (ServerHello, then the encrypted messages through
/// Finished), check the server CertificateVerify and Finished, and build the client
/// Finished.
///
/// Note:
/// - The number of records differs per server: tlz sends three, OpenSSL sends one per
///   message. On Error.Tlz_Client_Truncated read one more record and call again with
///   the longer flight, `state` is untouched.
///
/// Param:
/// state - *State (from `start`, the transcript advances on success)
/// server_flight - []const u8 (every server record so far, back to back)
/// out - []u8 (where the client Finished record is written)
///
/// Return:
/// - FinishResult
/// - Error.Tlz_Client_Truncated when the flight does not reach the server Finished yet
/// - Error.Tlz_Client_Decode on a malformed message
/// - Error.Tlz_Client_UnexpectedRecord or NotServerHello on a wrong record
/// - Error.Tlz_Client_CertificateTooLarge when the server chain is past
///   MAX_SERVER_CHAIN_DER
/// - Error.Tlz_Client_SignatureFailed when the CertificateVerify fails
/// - Error.Tlz_Client_ServerFinishedMismatch when the server Finished fails
pub fn finish(state: *State, server_flight: []const u8, out: []u8) Error!FinishResult {
    return finishInner(state, server_flight, out) catch |err| innerError(err);
}

/// The connection type `connectWith` returns for a binding.
///
/// Param:
/// binding - Binding (the backend, a build error when it is not compiled in)
///
/// Return:
/// - the OpenSSL connection for `.OPENSSL`
/// - a build error for `.DEFAULT` (the native client is `start` plus `finish`)
pub fn ConnectionFor(comptime binding: Binding) type {
    binding_mod.requireBuilt(binding);

    return switch (binding) {
        .DEFAULT => @compileError("tlz: Client.connectWith has no native backend. " ++
            "Use Client.start and Client.finish."),
        .OPENSSL => OpensslConnection,
    };
}

/// Start one client connection on the chosen backend, with chain and name verify.
///
/// Note:
/// - Only `.OPENSSL` is valid. `.DEFAULT` is a build error, the native client is
///   `start` plus `finish`.
/// - The first `handshake(&.{}, out)` on the result writes the ClientHello.
///
/// Param:
/// ca_path - []const u8 (PEM file with the trust anchors for the server chain)
/// host - []const u8 (the server DNS name, sent as SNI and checked in the certificate)
/// alpn_prefs - []const Alpn (the protocols to offer, empty means no ALPN)
/// binding - Binding (the backend, a build error when it is not compiled in)
///
/// Usage:
/// ```zig
/// var conn = try tlz.Client.connectWith("ca.pem", "example.com", &.{.H2}, .OPENSSL);
/// defer conn.deinit();
///
/// const hello = try conn.handshake(&.{}, &out);
/// // send hello, read the server flight into `flight`, then:
/// const finished = try conn.handshake(flight, &out);
/// ```
///
/// Return:
/// - ConnectionFor(binding) (not yet handshaken)
/// - Error.Tlz_Client_CaLoadFailed when the CA file cannot be loaded
/// - Error.Tlz_Client_HostMissing or HostTooLong on a bad host
pub fn connectWith(
    ca_path: []const u8,
    host: []const u8,
    alpn_prefs: []const Alpn,
    comptime binding: Binding,
) Error!ConnectionFor(binding) {
    return openssl_client.connect(ca_path, host, alpn_prefs) catch |err| opensslError(err);
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const connection = @import("connection.zig");
const pem = @import("crypto/pem.zig");
const RsaPrivateKey = @import("crypto/rsa/PrivateKey.zig");
const OpensslContext = @import("openssl/Context.zig");
const builtin = @import("builtin");

const EC_SCALAR_HEX =
    "0b76f7f1c7bf6e20029ddb566795e58da5ba63ffbdb914bf699bfbed3147d32c";

/// Self-signed CN=localhost, SAN DNS:localhost + IP:127.0.0.1. Its key is the
/// EC_SCALAR_HEX scalar, so the server CertificateVerify verifies against it.
const FIXTURE_CERT_HEX =
    "308201d43082017ba00302010202147a26ee491f091ac7c914f4a810c1ece713402574300a06082a" ++
    "8648ce3d040302302a3112301006035504030c096c6f63616c686f737431143012060355040a0c0b" ++
    "7a69782d746c732d706f63301e170d3236303632323132353432305a170d33363036313931323534" ++
    "32305a302a3112301006035504030c096c6f63616c686f737431143012060355040a0c0b7a69782d" ++
    "746c732d706f633059301306072a8648ce3d020106082a8648ce3d03010703420004c2a0121b298a" ++
    "c9cd389200e78d94e7bde1cc7cd8074795fab4f919799d40fdc231c5a90990ac8c6166ae472f33f7" ++
    "4fced097f2edb7b8a1974be66a4ab07f253ba37f307d301d0603551d0e04160414c34e1d0a36a439" ++
    "47709b539e16dd0213aa4196aa301f0603551d23041830168014c34e1d0a36a43947709b539e16dd" ++
    "0213aa4196aa300f0603551d130101ff040530030101ff301a0603551d110413301182096c6f6361" ++
    "6c686f737487047f000001300e0603551d0f0101ff040403020780300a06082a8648ce3d04030203" ++
    "4700304402200b012f119db9b95d990bc482cb63e8f81e337a08634904e4caf513dc10c8aa830220" ++
    "2fdfe79ff6d5403e753ddf2aa52671923b8a2c28126bcbf196bd6fb7ecbcb14e";

/// About 2027-01, inside the fixture validity window.
const NOW_SEC: i64 = 1_800_000_000;

fn serverKeyPair() !EcdsaP256.KeyPair {
    var scalar: [32]u8 = undefined;
    _ = try std.fmt.hexToBytes(&scalar, EC_SCALAR_HEX);

    return EcdsaP256.KeyPair.fromSecretKey(try EcdsaP256.SecretKey.fromBytes(scalar));
}

fn serverOptions(cert_der: []const u8, alpn_prefs: []const Alpn) !connection.HandshakeOptions {
    return .{
        .certificate_der = cert_der,
        .signing_key = .{ .ecdsa_p256 = try serverKeyPair() },
        .ephemeral_secret = @splat(0x99),
        .server_random = @splat(0x55),
        .alpn_prefs = alpn_prefs,
    };
}

fn readExactFd(fd: std.posix.fd_t, buf: []u8) !void {
    var done: usize = 0;

    while (done < buf.len) {
        const rc = std.os.linux.read(fd, buf[done..].ptr, buf.len - done);
        if (std.os.linux.errno(rc) != .SUCCESS) return error.ReadFailed;
        if (rc == 0) return error.EndOfStream;

        done += rc;
    }
}

fn readRecordFd(fd: std.posix.fd_t, buf: []u8) ![]const u8 {
    try readExactFd(fd, buf[0..5]);

    const len = std.mem.readInt(u16, buf[3..5], .big);
    try readExactFd(fd, buf[5 .. 5 + len]);

    return buf[0 .. 5 + len];
}

fn writeAllFd(fd: std.posix.fd_t, bytes: []const u8) !void {
    var done: usize = 0;

    while (done < bytes.len) {
        const rc = std.os.linux.write(fd, bytes[done..].ptr, bytes.len - done);
        if (std.os.linux.errno(rc) != .SUCCESS) return error.WriteFailed;

        done += rc;
    }
}

/// The server side of the socketpair test: one handshake, one request, one reply.
const SocketServer = struct {
    fd: std.posix.fd_t,
    cert: []const u8,

    fn run(self: SocketServer) void {
        // Best effort: the client side asserts the outcome, a server failure shows
        // up there as a short read
        self.serveOnce() catch |err| switch (err) {
            else => {},
        };
        _ = std.os.linux.close(self.fd);
    }

    fn serveOnce(self: SocketServer) !void {
        var hello_buf: [4096]u8 = undefined;
        const hello_rec = try readRecordFd(self.fd, &hello_buf);
        var out: [4096]u8 = undefined;
        var result = try connection.serverHandshake(
            try serverOptions(self.cert, &.{}),
            hello_rec[5..],
            &out,
        );
        try writeAllFd(self.fd, result.to_send);

        var finished_buf: [256]u8 = undefined;
        try result.connection.verifyClientFinished(try readRecordFd(self.fd, &finished_buf));

        var request_buf: [4096]u8 = undefined;
        var request_plain: [4096]u8 = undefined;
        const request_rec = try readRecordFd(self.fd, &request_buf);
        _ = try result.connection.readAppData(request_rec, &request_plain);

        var reply_buf: [4096]u8 = undefined;
        const reply = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nhi";
        try writeAllFd(self.fd, result.connection.writeAppData(reply, &reply_buf));
    }
};

/// Self-signed ECDSA P-256 CN=localhost, used as the trust anchor.
const EC_CERT_PEM =
    \\-----BEGIN CERTIFICATE-----
    \\MIIB1DCCAXugAwIBAgIUeibuSR8JGsfJFPSoEMHs5xNAJXQwCgYIKoZIzj0EAwIw
    \\KjESMBAGA1UEAwwJbG9jYWxob3N0MRQwEgYDVQQKDAt6aXgtdGxzLXBvYzAeFw0y
    \\NjA2MjIxMjU0MjBaFw0zNjA2MTkxMjU0MjBaMCoxEjAQBgNVBAMMCWxvY2FsaG9z
    \\dDEUMBIGA1UECgwLeml4LXRscy1wb2MwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNC
    \\AATCoBIbKYrJzTiSAOeNlOe94cx82AdHlfq0+Rl5nUD9wjHFqQmQrIxhZq5HLzP3
    \\T87Ql/Ltt7ihl0vmakqwfyU7o38wfTAdBgNVHQ4EFgQUw04dCjakOUdwm1OeFt0C
    \\E6pBlqowHwYDVR0jBBgwFoAUw04dCjakOUdwm1OeFt0CE6pBlqowDwYDVR0TAQH/
    \\BAUwAwEB/zAaBgNVHREEEzARgglsb2NhbGhvc3SHBH8AAAEwDgYDVR0PAQH/BAQD
    \\AgeAMAoGCCqGSM49BAMCA0cAMEQCIAsBLxGdubldmQvEgstj6PgeM3oIY0kE5Mr1
    \\E9wQyKqDAiAv3+ef9tVAPnU93yqlJnGSO4osKBJry/GWvW+37LyxTg==
    \\-----END CERTIFICATE-----
    \\
;

/// The key of EC_CERT_PEM.
const EC_KEY_PEM =
    \\-----BEGIN EC PRIVATE KEY-----
    \\MHcCAQEEIAt29/HHv24gAp3bVmeV5Y2lumP/vbkUv2mb++0xR9MsoAoGCCqGSM49
    \\AwEHoUQDQgAEwqASGymKyc04kgDnjZTnveHMfNgHR5X6tPkZeZ1A/cIxxakJkKyM
    \\YWauRy8z90/O0Jfy7be4oZdL5mpKsH8lOw==
    \\-----END EC PRIVATE KEY-----
    \\
;

const TEST_KEY: [record.KEY_LENGTH]u8 = @splat(0x24);
const TEST_IV: [record.IV_LENGTH]u8 = @splat(0x68);

/// The ChangeCipherSpec record a server sends for old middleboxes.
const CCS_RECORD = [_]u8{ CONTENT_TYPE_CCS, 3, 3, 0, 1, 1 };

/// A small Certificate then a Finished, only the framing is valid.
const TEST_MESSAGES = [_]u8{ 11, 0, 0, 3, 0xaa, 0xbb, 0xcc, 20, 0, 0, 2, 0xdd, 0xee };

/// Seal `parts` as consecutive handshake records under the test key.
fn testFlight(out: []u8, parts: []const []const u8) []const u8 {
    var len: usize = 0;
    for (parts, 0..) |part, sequence| {
        const rec = record.protect(out[len..], part, .HANDSHAKE, TEST_KEY, TEST_IV, sequence);
        len += rec.len;
    }

    return out[0..len];
}

/// Wrap a ClientHello into its plaintext record.
fn helloRecord(out: []u8, client_hello: []const u8) []const u8 {
    out[0] = CONTENT_TYPE_HANDSHAKE;
    std.mem.writeInt(u16, out[1..3], handshake.VERSION_TLS_1_2, .big);
    std.mem.writeInt(u16, out[3..5], @intCast(client_hello.len), .big);
    @memcpy(out[5..][0..client_hello.len], client_hello);

    return out[0 .. 5 + client_hello.len];
}

/// Path of a file inside a testing tmp dir, relative to the working directory.
fn tmpPath(buf: []u8, tmp: *const std.testing.TmpDir, name: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf, ".zig-cache/tmp/{s}/{s}", .{
        tmp.sub_path,
        name,
    });
}

/// Self-signed RSA-2048 CN=localhost, SAN DNS:localhost + IP:127.0.0.1, signed with
/// sha256WithRSAEncryption, valid 2026-06-22 to 2036-06-19.
const RSA_CERT_PEM =
    \\-----BEGIN CERTIFICATE-----
    \\MIIDBDCCAeygAwIBAgIUNtbUNl9Ei7fFAmUe+3fVLItifZwwDQYJKoZIhvcNAQEL
    \\BQAwFDESMBAGA1UEAwwJbG9jYWxob3N0MB4XDTI2MDYyMjAwMDAwMFoXDTM2MDYx
    \\OTAwMDAwMFowFDESMBAGA1UEAwwJbG9jYWxob3N0MIIBIjANBgkqhkiG9w0BAQEF
    \\AAOCAQ8AMIIBCgKCAQEA4iv7pZYRgU/zI7NXEN2+8aiALR8DI7k8Z1J3uNqlN3FK
    \\xHh9v41o14xHgTAarfE2KdRVaQ4PrtgxlCWnWvq7RbD1WZA/9Ox1Bl2H8muocHcD
    \\qsI5vn3SPoyCKTPjdbei5/nle+RiLvChK7kUFU7Ed0c/LjHCDf2qb1z9U7rNmNmS
    \\IQCl/b5Ng7y+vu4Ai8ytMCZnUN+GhhMPPTEX0C1Zk6Rb2UidgfNXcWPiHYG7IYmW
    \\25++qc3R+E78SDsA6VMVteqmO1V2RKzLUUvY52rzKSAdbE5GSymciJKMFqnnlViE
    \\BvOUa3jsIhGMsEVGJ4SOOGAcX9F5oK9cegpyd2rcQwIDAQABo04wTDAdBgNVHQ4E
    \\FgQUVovuoiFFdtAEPMt8hFAlINHRzy0wDwYDVR0TAQH/BAUwAwEB/zAaBgNVHREE
    \\EzARgglsb2NhbGhvc3SHBH8AAAEwDQYJKoZIhvcNAQELBQADggEBANEEvvIiruhY
    \\xPsHlJU31QXlMfIWyAYvo7ibQ0nUdJsIEmIeS/sIcHzmtQueWthBglsvU9HS6pmx
    \\EgwfomsaMHJ7X8qcDz/nThoQx22J9RHnYRvCzRGtA4oLuG3WiEs1p7VDgh30/txm
    \\L41iUkV7u6KyiwInoRek4FJnCVMRtfiET2hJbTaQRqtZgRhEejm0QaRh/4xgWeV2
    \\McHV5REHy76qrvtw8PyPSg5yKmbYkS8KNyTRyh0MNlSp+VMWuLoI+qMGaJpH+PxF
    \\ju4vZ7z1lrvdC0VpbvAMreMeIsowPdMmCCdCZSCkYvd3kiyi7jXdzxHOrIpUI+ar
    \\A6t1yG9DFtw=
    \\-----END CERTIFICATE-----
;

/// The key of RSA_CERT_PEM.
const RSA_KEY_PEM =
    \\-----BEGIN PRIVATE KEY-----
    \\MIIEvgIBADANBgkqhkiG9w0BAQEFAASCBKgwggSkAgEAAoIBAQDiK/ullhGBT/Mj
    \\s1cQ3b7xqIAtHwMjuTxnUne42qU3cUrEeH2/jWjXjEeBMBqt8TYp1FVpDg+u2DGU
    \\Jada+rtFsPVZkD/07HUGXYfya6hwdwOqwjm+fdI+jIIpM+N1t6Ln+eV75GIu8KEr
    \\uRQVTsR3Rz8uMcIN/apvXP1Tus2Y2ZIhAKX9vk2DvL6+7gCLzK0wJmdQ34aGEw89
    \\MRfQLVmTpFvZSJ2B81dxY+IdgbshiZbbn76pzdH4TvxIOwDpUxW16qY7VXZErMtR
    \\S9jnavMpIB1sTkZLKZyIkowWqeeVWIQG85RreOwiEYywRUYnhI44YBxf0Xmgr1x6
    \\CnJ3atxDAgMBAAECggEACaafz9KF/7MWKG1UJ0OXDL/IbGR44VLbqXsC4c/uod2D
    \\N7v+fah+k0gImxIe6VI0IffOBzQS5j6SawRqTj8Js7EX3xEBMaXPXoyqKuV+JAJo
    \\FSbBiQfca0/alACDUbgayvRGXxGBQQiCkBePLFOWnZJcN0/nPGqZFbRtmN+NO1rk
    \\zTD46uKfBAFMKZLbWrK8plECMfea5h+/ysnfhpZXv5nAXuPY6cvwgDTZvphQdB4l
    \\4mjAtuI6oEYUL4CVga1NE57vC02RxJBwylmxznJyJcRdLl52kSgOMU3xV9isrrZT
    \\88s9Ds5ZxtGqaWUmbF+pHW1wxzTmJhrCXxEGtsrmAQKBgQD5u1KiuTlPnnVgIRfT
    \\thzF5pBp6Ynwbw/Q0SMkF/E7yxkPDdLWMY43WIikRj9IyfDnIRxdGEBkprF7/Sm/
    \\ehGVGRDNNT3eRaZ04jLP/EbksO9hF49ro/FlHSaaVrDSAsW3F8HBp8NQC9Sgpdlf
    \\XwnxZsP35wpISF1hWV5be0yWAQKBgQDn2UYCjGCRFdBNdsqxbgGemPBu60/U0leE
    \\T8xg42jN6tO2j0vesKp83NFcAl71NYh7rl8G+WnFJ3DgrjrFAPbTa6VJdnNnpjV+
    \\3o2CSqSTAReFM2khRIZodCbQ3Ad/6P00RnahpciBemQsQKeyGRMrhrkBZbiPIWch
    \\LgBIniOaQwKBgGcmxsVL+K44Z4cjZDIgoNXlnHUC7+UOGtxH5ln8QbpO87TSIuoy
    \\YeneeeJQ2cb5EraFaK/TWpW4fMsYEOx0QVrylYwNl9Z9snnJDO/35liD9PyHvMfb
    \\WdRILC/H6xVz67Lq7y9MWlJv8I3Cs3y/Rt4dcoitOAQPT/Lr9RuYXFQBAoGBAM0U
    \\QXsrlJeBRhnfQ/eiKMiS28ohVyIXVNZyh4QEY8YRO2g2ZJP8jTGZWY8bgcdArRNJ
    \\8ECJCegctRnow49TBQGKLFBI+Ffsi1FHpsBjKiPmSVnHWezVYlaut07z8aZQ/vfo
    \\hDMEI9Fz43vJTQyaZXyQ1MDJq3DfyQtuV03ko/VlAoGBAJiRuT9T8EQO0gJoaS6g
    \\W/+g7A+JUZnqIrCiL9JAaWzOy4TdKtEgbDQsLH1NfVclcnti5C/6wlCqvPcSQtF/
    \\ZGgEuI4ajyq60Un5tOiB1rbJ5sahSLgpM21Ph6kkC6nxTuKfRPpu1+L92SFZBFrX
    \\sIWllpzoV5pFqYoMGir8MZfp
    \\-----END PRIVATE KEY-----
;

const RSA_4096_CONTENT = "tlz client: RSA-4096 PSS over SHA-256";

/// The DER RSAPublicKey of a 4096-bit key.
const RSA_4096_PUBLIC_HEX =
    "3082020a0282020100ac2848b4bef2e65898ab245f7ff596a23d75bc8da20d685eacbeb38bb776bf" ++
    "4c208fbd90ae5fa8639c734a972a2a5c9f08209047f5bff55b38b2adf435123735908d36c2b879ab" ++
    "d463ab0de7397372792dce4f791b1e61313bd2a62688e4c866f0b4c008791683cd1df549e8ab7047" ++
    "93f0a0f1373ee05dbe61992ce0c512b88ff6b39426c3297376fe3861140985b4f9c207c036c605e7" ++
    "da34e55389acb1d5682bdb328f84f0c0261b469b0d137f2aa89e7dedd6d93786374533b6d91d9dcf" ++
    "d66eed8885f10538cc374fe5c82799651a0b7f3b2724af972d7b86d424d1ae934c084231aab3e8f3" ++
    "ebffef5063116aedc71a527846dfe8fcb343015a2637f59978e13a4f62caeef39c45dd14bc03a395" ++
    "bcb1c6f252613add70e401450a3a98740bc05dba872e5b0cfd9708d864d03df141263be45ef0ac71" ++
    "8aaa5e520968c9344be4e649245390925895b8ae927501963d6b6583853a761e9c9a4cdfacef31a0" ++
    "97662cda86d9a01873ff2ab70b4d013489166b9922eb0b9a51b0c44c7a8b3ae665654dce3975416f" ++
    "bb0bca37f9a54298b7171951d104b4a856437be59a8bf5afa9810799335cba274ce4b98384b801ac" ++
    "3ae940c59f1d3cc27d7586ed2eb54c2ca51313301be5c1aaf2db0eb67757d1fe54f500fcc52b14f4" ++
    "f030f51819de25ebad2a311c9fdaa591d039b2b3ed8493543b81a4928542baeaba3b2503b582d5d6" ++
    "070203010001";

/// That key's PSS signature over RSA_4096_CONTENT, SHA-256 with a 32 byte salt
/// (openssl dgst).
const RSA_4096_SIGNATURE_HEX =
    "151f42bd4fe233fb7a9b374ef017708b285f0583d4039060f6a0aa20dd494fe59c57afff542ef3a6" ++
    "7b470b59038e7e23b692c7592d02f5e12fc8214983cab474b9b9a95b17f18f76c2fba2e0286c7c68" ++
    "9d71e2ffb8fe35933521f423b8ae23e9834559bfb2324ca3d346e484770b9b7f39e7e629f957bbb3" ++
    "e5282e7154ccdf1ddb82aa0858a2ccdc96a64505374131548fd6014bd2fa944abbc7b1026f381adc" ++
    "9f358f09bcb7ac84c583eb94efd046ba0b42d00d317b279deac5c24d5d2e056844646d2aec491ce3" ++
    "ee4e2fddd9c5d55aceb395c738ec8953fc92d5b893efe6480f520a81abfa10fa82a236202a6bfbe4" ++
    "67a83bbebee24c8e6570d7ff820e9db89b1566980c948083cf44e79abb413c9dfeb3bb825673704d" ++
    "dab029e5fee0c92fe4f7a2ebd619df3aa381c60c2de3ea8f98b9377c0408162743a4c99a54cf87b4" ++
    "fd97fdea81a440b0e2f5b9ca8c831a74e4803620974de723721ea3ceb09995cb07b804d51e53a504" ++
    "aba6fec5ad24ac5da7d283b224c322cd3b635ccdaf4adff7d0988cbb7bb3f0a096c74bb9f6abdd2d" ++
    "6bedb493fb83c5839d04e85086b62101bfc246ba80ac0cd1af5ed39ec7c8a774a327db6459286449" ++
    "5f6f7c7d12fff41900431bae41a9a7048affb22c1adffcfd24206c40fba3acb8c48ba7e5366e7520" ++
    "28d54712fea772534dd17a2fa124a1ec6ad0f43874722884f8240ead5e3936ac";

/// Options of a tlz server that signs with the RSA key.
fn rsaServerOptions(cert_der: []const u8) !connection.HandshakeOptions {
    var key_buf: [2048]u8 = undefined;
    const key_der = try pem.pemToDer(&key_buf, RSA_KEY_PEM);

    return .{
        .certificate_der = cert_der,
        .signing_key = .{ .rsa = try RsaPrivateKey.fromDer(key_der, true) },
        .ephemeral_secret = @splat(0x99),
        .server_random = @splat(0x55),
    };
}

/// The ClientHello bytes for one server name.
fn helloWithName(server_name: ?[]const u8, out: []u8) Error![]const u8 {
    const started = try start(.{
        .client_random = @splat(0x11),
        .ephemeral_secret = @splat(0x42),
        .server_name = server_name,
    }, out);

    return started.client_hello;
}

/// The server_name a tlz server reads out of the ClientHello for `server_name`.
fn sentName(server_name: ?[]const u8, out: []u8) !?[]const u8 {
    return switch (handshake.parseClientHello(try helloWithName(server_name, out))) {
        .ok => |hello| hello.sni,
        else => error.HelloRefused,
    };
}

/// A CertificateVerify body.
fn certVerifyBody(out: []u8, scheme: SignatureScheme, sig_bytes: []const u8) []const u8 {
    var writer: Writer = .{ .buf = out };
    writer.writeU16(@intFromEnum(scheme));
    writer.writeU16(@intCast(sig_bytes.len));
    writer.writeBytes(sig_bytes);

    return writer.slice();
}

/// Chain fixture (ECDSA P-256): root (CA) -> intermediate (CA, pathlen 0) -> leaf
/// (CN=localhost, its key is EC_SCALAR_HEX), valid 2026-06-22 to 2036-06-19.
const CHAIN_ROOT_HEX =
    "308201753082011aa003020102021412d38e7f5cebe2037a682acad809aa89553352ce300a06082a" ++
    "8648ce3d04030230183116301406035504030c0d746c7a2d746573742d726f6f74301e170d323630" ++
    "3632323030303030305a170d3336303631393030303030305a30183116301406035504030c0d746c" ++
    "7a2d746573742d726f6f743059301306072a8648ce3d020106082a8648ce3d0301070342000403b2" ++
    "aa2e1476f47c82fba4d6d6770550b98753de1d9110de779642680cea2dcf6a5acfe48151b99b524d" ++
    "82a8b67ad4cd69e90dd277f671b71bdbedc63eaab932a3423040301d0603551d0e04160414720fd2" ++
    "1b83bcfd4101a837b74b220b173962aae6300f0603551d130101ff040530030101ff300e0603551d" ++
    "0f0101ff040403020204300a06082a8648ce3d0403020349003046022100d0378f9f3bf778978010" ++
    "ef6c6854e713496644e66dde4dc06dc496ba21da8aec022100ebfe4279b88a56043ea5feceaaba97" ++
    "d43d4442f03620bf2e8b204b117a372bd4";

const CHAIN_INT_HEX =
    "3082016030820106a003020102021444d15c238a98ae85865ca7036a00a2728276f7a4300a06082a" ++
    "8648ce3d04030230183116301406035504030c0d746c7a2d746573742d726f6f74301e170d323630" ++
    "3632323030303030305a170d3336303631393030303030305a3020311e301c06035504030c15746c" ++
    "7a2d746573742d696e7465726d6564696174653059301306072a8648ce3d020106082a8648ce3d03" ++
    "0107034200043c345b400f4c5930a990be8f5e0704e976956677e1074735b3b8a7c967491e9e2ee1" ++
    "cc02c0f650b928a0f9a5839bd65d292c2a49b3877bb600714bdec61283a4a326302430120603551d" ++
    "130101ff040830060101ff020100300e0603551d0f0101ff040403020204300a06082a8648ce3d04" ++
    "0302034800304502207c89901ad9c38479410602461a7fef64f94e8f727a8cb2c6f6defd60c87fec" ++
    "45022100979716ef161397cd3e8ed15948a70eb5d890816d0efa93feee0c51a1318a19e4";

const CHAIN_LEAF_HEX =
    "3082016d30820112a00302010202140b0652e6eeae3faa07b737d48a673aa3c66f03da300a06082a" ++
    "8648ce3d0403023020311e301c06035504030c15746c7a2d746573742d696e7465726d6564696174" ++
    "65301e170d3236303632323030303030305a170d3336303631393030303030305a30143112301006" ++
    "035504030c096c6f63616c686f73743059301306072a8648ce3d020106082a8648ce3d0301070342" ++
    "0004c2a0121b298ac9cd389200e78d94e7bde1cc7cd8074795fab4f919799d40fdc231c5a90990ac" ++
    "8c6166ae472f33f74fced097f2edb7b8a1974be66a4ab07f253ba3363034300c0603551d130101ff" ++
    "04023000300e0603551d0f0101ff04040302078030140603551d11040d300b82096c6f63616c686f" ++
    "7374300a06082a8648ce3d0403020349003046022100f724830e7e4e1cfdea11da733b7ef4360a71" ++
    "c31653f306c33f27450288ca53a1022100850440280d6c6f236b618bb3ae386e4ea4f6dccf30f93b" ++
    "33252838ebf4a54ec6";

/// A result with nothing kept yet.
fn emptyResult() FinishResult {
    return .{
        .client_finished = &.{},
        .connection = undefined,
    };
}

test "tlz: client, handshake against the tlz server in memory" {
    var cert_buf: [512]u8 = undefined;
    const cert_der = try std.fmt.hexToBytes(&cert_buf, FIXTURE_CERT_HEX);
    var hello_buf: [512]u8 = undefined;
    var server_out: [4096]u8 = undefined;
    var finished_buf: [128]u8 = undefined;

    const started = try start(.{
        .client_random = @splat(0x11),
        .ephemeral_secret = @splat(0x42),
        .alpn = &.{.H2},
    }, &hello_buf);
    var state = started.state;
    var server = try connection.serverHandshake(
        try serverOptions(cert_der, &.{.H2}),
        started.client_hello,
        &server_out,
    );
    var finished = try finish(&state, server.to_send, &finished_buf);

    try std.testing.expectEqual(Alpn.H2, finished.alpn.?);
    try std.testing.expectEqualSlices(u8, cert_der, finished.serverCertDer());
    try finished.verifyServerCert(cert_der, "localhost", NOW_SEC);
    try server.connection.verifyClientFinished(finished.client_finished);
}

test "tlz: client, application data flows both ways after the handshake" {
    var cert_buf: [512]u8 = undefined;
    const cert_der = try std.fmt.hexToBytes(&cert_buf, FIXTURE_CERT_HEX);
    var hello_buf: [512]u8 = undefined;
    var server_out: [4096]u8 = undefined;
    var finished_buf: [128]u8 = undefined;
    const started = try start(.{
        .client_random = @splat(0x11),
        .ephemeral_secret = @splat(0x42),
    }, &hello_buf);
    var state = started.state;
    var server = try connection.serverHandshake(
        try serverOptions(cert_der, &.{}),
        started.client_hello,
        &server_out,
    );
    var finished = try finish(&state, server.to_send, &finished_buf);
    var c2s_buf: [256]u8 = undefined;
    var s2c_buf: [256]u8 = undefined;
    var server_in: [256]u8 = undefined;
    var client_in: [256]u8 = undefined;

    const c2s = finished.connection.writeAppData("ping from client", &c2s_buf);
    const s2c = server.connection.writeAppData("pong from server", &s2c_buf);

    try std.testing.expectEqualSlices(
        u8,
        "ping from client",
        try server.connection.readAppData(c2s, &server_in),
    );
    try std.testing.expectEqualSlices(
        u8,
        "pong from server",
        try finished.connection.readAppData(s2c, &client_in),
    );
}

test "tlz: client, no ALPN offered gives no ALPN selected" {
    var cert_buf: [512]u8 = undefined;
    const cert_der = try std.fmt.hexToBytes(&cert_buf, FIXTURE_CERT_HEX);
    var hello_buf: [512]u8 = undefined;
    var server_out: [4096]u8 = undefined;
    var finished_buf: [128]u8 = undefined;
    const started = try start(.{
        .client_random = @splat(0x11),
        .ephemeral_secret = @splat(0x42),
    }, &hello_buf);
    var state = started.state;
    const server = try connection.serverHandshake(
        try serverOptions(cert_der, &.{.H2}),
        started.client_hello,
        &server_out,
    );

    const finished = try finish(&state, server.to_send, &finished_buf);

    try std.testing.expect(finished.alpn == null);
}

test "tlz: client, tampered server flight fails" {
    var cert_buf: [512]u8 = undefined;
    const cert_der = try std.fmt.hexToBytes(&cert_buf, FIXTURE_CERT_HEX);
    var hello_buf: [512]u8 = undefined;
    var server_out: [4096]u8 = undefined;
    var finished_buf: [128]u8 = undefined;
    const started = try start(.{
        .client_random = @splat(0x11),
        .ephemeral_secret = @splat(0x42),
    }, &hello_buf);
    var state = started.state;
    const server = try connection.serverHandshake(
        try serverOptions(cert_der, &.{}),
        started.client_hello,
        &server_out,
    );
    server_out[server.to_send.len - 1] ^= 0x01;

    try std.testing.expectError(
        Error.Tlz_Client_BadRecordMac,
        finish(&state, server.to_send, &finished_buf),
    );
}

test "tlz: client, flight that does not start with a handshake record is unexpected" {
    var hello_buf: [512]u8 = undefined;
    var finished_buf: [128]u8 = undefined;
    const started = try start(.{
        .client_random = @splat(0x11),
        .ephemeral_secret = @splat(0x42),
    }, &hello_buf);
    var state = started.state;
    const flight = [_]u8{ 21, 3, 3, 0, 2, 2, 40 };

    try std.testing.expectError(
        Error.Tlz_Client_UnexpectedRecord,
        finish(&state, &flight, &finished_buf),
    );
}

test "tlz: client, empty flight is truncated" {
    var hello_buf: [512]u8 = undefined;
    var finished_buf: [128]u8 = undefined;
    const started = try start(.{
        .client_random = @splat(0x11),
        .ephemeral_secret = @splat(0x42),
    }, &hello_buf);
    var state = started.state;

    try std.testing.expectError(Error.Tlz_Client_Truncated, finish(&state, &.{}, &finished_buf));
}

test "tlz: client, ServerHello without a key share is refused" {
    var server_hello: [44]u8 = @splat(0);
    server_hello[0] = @intFromEnum(HandshakeType.SERVER_HELLO);
    server_hello[3] = 40;
    server_hello[4] = 0x03;
    server_hello[5] = 0x03;
    server_hello[39] = 0x13;
    server_hello[40] = 0x01;

    try std.testing.expectError(
        Error.Tlz_Client_NoServerKeyShare,
        parseServerHello(&server_hello),
    );
}

test "tlz: client, parseSelectedAlpn on garbage is null" {
    try std.testing.expect(parseSelectedAlpn(&[_]u8{ 0x00, 0x09, 0x00 }) == null);
}

test "tlz: client, ClientHello offers TLS 1.3 and ALPN" {
    var hello_buf: [512]u8 = undefined;

    const started = try start(.{
        .client_random = @splat(0x11),
        .ephemeral_secret = @splat(0x42),
        .alpn = &.{ .H2, .HTTP_1_1 },
    }, &hello_buf);
    const parsed = handshake.parseClientHello(started.client_hello);

    try std.testing.expect(parsed == .ok);
    try std.testing.expect(parsed.ok.offers_tls13);
    try std.testing.expect(parsed.ok.hasKeyShare(.X25519));
    try std.testing.expect(parsed.ok.alpn != null);
}

test "tlz: client, handshake over a socketpair with real fds" {
    if (builtin.target.os.tag != .linux) return error.SkipZigTest;

    const linux = std.os.linux;
    var cert_buf: [512]u8 = undefined;
    const cert_der = try std.fmt.hexToBytes(&cert_buf, FIXTURE_CERT_HEX);
    var pair: [2]std.posix.fd_t = undefined;
    const rc = linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM, 0, &pair);
    try std.testing.expect(std.os.linux.errno(rc) == .SUCCESS);
    const client_fd = pair[0];
    defer _ = linux.close(client_fd);

    const server: SocketServer = .{
        .fd = pair[1],
        .cert = cert_der,
    };
    const thread = try std.Thread.spawn(.{}, SocketServer.run, .{server});
    defer thread.join();

    var hello_buf: [512]u8 = undefined;
    const started = try start(.{
        .client_random = @splat(0x11),
        .ephemeral_secret = @splat(0x42),
    }, &hello_buf);
    var state = started.state;
    var hello_rec: [600]u8 = undefined;
    try writeAllFd(client_fd, helloRecord(&hello_rec, started.client_hello));

    var flight_buf: [4096]u8 = undefined;
    var flight_len: usize = 0;
    for (0..3) |_| flight_len += (try readRecordFd(client_fd, flight_buf[flight_len..])).len;

    var finished_buf: [256]u8 = undefined;
    var finished = try finish(&state, flight_buf[0..flight_len], &finished_buf);
    try writeAllFd(client_fd, finished.client_finished);

    var request_buf: [256]u8 = undefined;
    const request = "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n";
    try writeAllFd(client_fd, finished.connection.writeAppData(request, &request_buf));

    var reply_rec: [4096]u8 = undefined;
    var reply_plain: [4096]u8 = undefined;
    const reply = try finished.connection.readAppData(
        try readRecordFd(client_fd, &reply_rec),
        &reply_plain,
    );

    try std.testing.expect(std.mem.find(u8, reply, "200 OK") != null);
}

test "tlz: client, ConnectionFor OPENSSL is the OpenSSL connection" {
    if (comptime binding_mod.isBuilt(.OPENSSL)) {
        try std.testing.expect(ConnectionFor(.OPENSSL) == OpensslConnection);
    } else {
        return error.SkipZigTest;
    }
}

test "tlz: client, connectWith OPENSSL writes a ClientHello" {
    if (comptime binding_mod.isBuilt(.OPENSSL)) {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        try tmp.dir.writeFile(std.testing.io, .{
            .sub_path = "ca.pem",
            .data = EC_CERT_PEM,
        });
        var ca_path_buf: [128]u8 = undefined;
        const ca_path = try tmpPath(&ca_path_buf, &tmp, "ca.pem");

        var conn = try connectWith(ca_path, "localhost", &.{.H2}, .OPENSSL);
        defer conn.deinit();

        var out: [4096]u8 = undefined;
        const hello = try conn.handshake(&.{}, &out);

        try std.testing.expect(hello.len > 0);
        try std.testing.expectEqual(CONTENT_TYPE_HANDSHAKE, hello[0]);
    } else {
        return error.SkipZigTest;
    }
}

test "tlz: client, connectWith OPENSSL with a missing CA fails to load" {
    if (comptime binding_mod.isBuilt(.OPENSSL)) {
        try std.testing.expectError(
            Error.Tlz_Client_CaLoadFailed,
            connectWith("tlz-does-not-exist-ca.pem", "localhost", &.{}, .OPENSSL),
        );
    } else {
        return error.SkipZigTest;
    }
}

test "tlz: client, connectWith OPENSSL with an empty host is missing" {
    if (comptime binding_mod.isBuilt(.OPENSSL)) {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        try tmp.dir.writeFile(std.testing.io, .{
            .sub_path = "ca.pem",
            .data = EC_CERT_PEM,
        });
        var ca_path_buf: [128]u8 = undefined;
        const ca_path = try tmpPath(&ca_path_buf, &tmp, "ca.pem");

        try std.testing.expectError(
            Error.Tlz_Client_HostMissing,
            connectWith(ca_path, "", &.{}, .OPENSSL),
        );
    } else {
        return error.SkipZigTest;
    }
}

test "tlz: client, innerError keeps OutputTooSmall" {
    try std.testing.expectEqual(
        Error.Tlz_Client_OutputTooSmall,
        innerError(error.Tlz_Record_OutputTooSmall),
    );
}

test "tlz: client, a flight cut anywhere is truncated then completes" {
    var cert_buf: [512]u8 = undefined;
    const cert_der = try std.fmt.hexToBytes(&cert_buf, FIXTURE_CERT_HEX);
    var hello_buf: [512]u8 = undefined;
    var server_out: [4096]u8 = undefined;
    var finished_buf: [128]u8 = undefined;
    const started = try start(.{
        .client_random = @splat(0x11),
        .ephemeral_secret = @splat(0x42),
    }, &hello_buf);
    var state = started.state;
    var server = try connection.serverHandshake(
        try serverOptions(cert_der, &.{}),
        started.client_hello,
        &server_out,
    );

    for (0..server.to_send.len) |cut| {
        try std.testing.expectError(
            Error.Tlz_Client_Truncated,
            finish(&state, server.to_send[0..cut], &finished_buf),
        );
    }

    const finished = try finish(&state, server.to_send, &finished_buf);
    try server.connection.verifyClientFinished(finished.client_finished);
}

test "tlz: client, openFlight joins one record per message" {
    var wire: [256]u8 = undefined;
    var plain: [256]u8 = undefined;
    const flight = testFlight(&wire, &.{ TEST_MESSAGES[0..7], TEST_MESSAGES[7..] });
    var reader: Reader = .{ .buf = flight };

    const messages = try openFlight(&reader, &plain, TEST_KEY, TEST_IV);

    try std.testing.expectEqualSlices(u8, &TEST_MESSAGES, messages);
}

test "tlz: client, openFlight joins a message split over records" {
    var wire: [256]u8 = undefined;
    var plain: [256]u8 = undefined;
    const flight = testFlight(&wire, &.{
        TEST_MESSAGES[0..2],
        TEST_MESSAGES[2..9],
        TEST_MESSAGES[9..],
    });
    var reader: Reader = .{ .buf = flight };

    const messages = try openFlight(&reader, &plain, TEST_KEY, TEST_IV);

    try std.testing.expectEqualSlices(u8, &TEST_MESSAGES, messages);
}

test "tlz: client, openFlight skips a ChangeCipherSpec" {
    var wire: [256]u8 = undefined;
    var plain: [256]u8 = undefined;
    @memcpy(wire[0..CCS_RECORD.len], &CCS_RECORD);
    const flight = testFlight(wire[CCS_RECORD.len..], &.{&TEST_MESSAGES});
    var reader: Reader = .{ .buf = wire[0 .. CCS_RECORD.len + flight.len] };

    const messages = try openFlight(&reader, &plain, TEST_KEY, TEST_IV);

    try std.testing.expectEqualSlices(u8, &TEST_MESSAGES, messages);
}

test "tlz: client, openFlight past the buffer is OutputTooSmall" {
    var wire: [256]u8 = undefined;
    var plain: [10]u8 = undefined;
    const flight = testFlight(&wire, &.{ TEST_MESSAGES[0..7], TEST_MESSAGES[7..] });
    var reader: Reader = .{ .buf = flight };

    try std.testing.expectError(
        error.Tlz_Record_OutputTooSmall,
        openFlight(&reader, &plain, TEST_KEY, TEST_IV),
    );
}

test "tlz: client, a whole but malformed ServerHello is decode" {
    var hello_buf: [512]u8 = undefined;
    var finished_buf: [128]u8 = undefined;
    const started = try start(.{
        .client_random = @splat(0x11),
        .ephemeral_secret = @splat(0x42),
    }, &hello_buf);
    var state = started.state;
    const flight = [_]u8{ CONTENT_TYPE_HANDSHAKE, 3, 3, 0, 5, 2, 0, 0, 1, 3 };

    try std.testing.expectError(
        Error.Tlz_Client_Decode,
        finish(&state, &flight, &finished_buf),
    );
}

test "tlz: client, handshake and data against an OpenSSL server" {
    if (comptime binding_mod.isBuilt(.OPENSSL)) {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        try tmp.dir.writeFile(std.testing.io, .{
            .sub_path = "cert.pem",
            .data = EC_CERT_PEM,
        });
        try tmp.dir.writeFile(std.testing.io, .{
            .sub_path = "key.pem",
            .data = EC_KEY_PEM,
        });
        var cert_path_buf: [128]u8 = undefined;
        var key_path_buf: [128]u8 = undefined;
        var ctx = try OpensslContext.init(std.testing.allocator, .{
            .cert_path = try tmpPath(&cert_path_buf, &tmp, "cert.pem"),
            .key_path = try tmpPath(&key_path_buf, &tmp, "key.pem"),
        });
        defer ctx.deinit();
        var server = try ctx.newConnection();
        defer server.deinit();

        var hello_buf: [512]u8 = undefined;
        var hello_rec: [600]u8 = undefined;
        var server_out: [4096]u8 = undefined;
        var finished_buf: [128]u8 = undefined;
        const started = try start(.{
            .client_random = @splat(0x11),
            .ephemeral_secret = @splat(0x42),
        }, &hello_buf);
        var state = started.state;

        const hello = helloRecord(&hello_rec, started.client_hello);
        const flight = try server.handshake(hello, &server_out);
        var finished = try finish(&state, flight, &finished_buf);

        // The answer to the Finished is the session tickets, one record each.
        const tickets = try server.handshake(finished.client_finished, &server_out);
        try std.testing.expect(server.handshakeDone());

        var plain: [4096]u8 = undefined;
        var reader: Reader = .{ .buf = tickets };
        while (reader.remaining() > 0) {
            const record_pos = reader.pos;
            _ = try readRecord(&reader, CONTENT_TYPE_APPLICATION_DATA);
            const rec = tickets[record_pos..reader.pos];
            const data = try finished.connection.readAppData(rec, &plain);
            try std.testing.expectEqual(@as(usize, 0), data.len);
        }

        const reply = try server.writeAppData("pong", &server_out);
        try std.testing.expectEqualSlices(
            u8,
            "pong",
            try finished.connection.readAppData(reply, &plain),
        );

        var sealed: [128]u8 = undefined;
        const request = finished.connection.writeAppData("ping", &sealed);
        try std.testing.expectEqualSlices(u8, "ping", try server.readAppData(request, &plain));
    } else {
        return error.SkipZigTest;
    }
}

test "tlz: client, handshake against an RSA server" {
    var cert_buf: [1024]u8 = undefined;
    const cert_der = try pem.pemToDer(&cert_buf, RSA_CERT_PEM);
    var hello_buf: [512]u8 = undefined;
    var server_out: [4096]u8 = undefined;
    var finished_buf: [128]u8 = undefined;
    const started = try start(.{
        .client_random = @splat(0x11),
        .ephemeral_secret = @splat(0x42),
    }, &hello_buf);
    var state = started.state;
    var server = try connection.serverHandshake(
        try rsaServerOptions(cert_der),
        started.client_hello,
        &server_out,
    );

    var finished = try finish(&state, server.to_send, &finished_buf);

    try finished.verifyServerCert(cert_der, "localhost", NOW_SEC);
    try server.connection.verifyClientFinished(finished.client_finished);
}

test "tlz: client, an RSA signature under an ECDSA certificate fails" {
    var cert_buf: [512]u8 = undefined;
    const cert_der = try std.fmt.hexToBytes(&cert_buf, FIXTURE_CERT_HEX);
    var hello_buf: [512]u8 = undefined;
    var server_out: [4096]u8 = undefined;
    var finished_buf: [128]u8 = undefined;
    const started = try start(.{
        .client_random = @splat(0x11),
        .ephemeral_secret = @splat(0x42),
    }, &hello_buf);
    var state = started.state;

    const server = try connection.serverHandshake(
        try rsaServerOptions(cert_der),
        started.client_hello,
        &server_out,
    );

    try std.testing.expectError(
        Error.Tlz_Client_SignatureFailed,
        finish(&state, server.to_send, &finished_buf),
    );
}

test "tlz: client, CertificateVerify with rsa_pkcs1_sha256 is unsupported" {
    var cert_buf: [1024]u8 = undefined;
    const cert_der = try pem.pemToDer(&cert_buf, RSA_CERT_PEM);
    var cert_msg_buf: [1100]u8 = undefined;
    const cert_msg = certificate.buildCertificate(&cert_msg_buf, cert_der);
    var body_buf: [300]u8 = undefined;
    const sig_bytes: [256]u8 = @splat(0x01);
    const body = certVerifyBody(&body_buf, .RSA_PKCS1_SHA256, &sig_bytes);

    try std.testing.expectError(
        Error.Tlz_Client_UnsupportedSignatureScheme,
        verifyCertificateVerify(cert_msg[4..], body, @splat(0x33)),
    );
}

test "tlz: client, verifyRsa accepts a 4096-bit signature" {
    var public_buf: [600]u8 = undefined;
    var sig_buf: [512]u8 = undefined;
    const public_raw = try std.fmt.hexToBytes(&public_buf, RSA_4096_PUBLIC_HEX);
    const sig_bytes = try std.fmt.hexToBytes(&sig_buf, RSA_4096_SIGNATURE_HEX);

    try verifyRsa(public_raw, sig_bytes, RSA_4096_CONTENT);
}

test "tlz: client, verifyRsa on other content fails the signature" {
    var public_buf: [600]u8 = undefined;
    var sig_buf: [512]u8 = undefined;
    const public_raw = try std.fmt.hexToBytes(&public_buf, RSA_4096_PUBLIC_HEX);
    const sig_bytes = try std.fmt.hexToBytes(&sig_buf, RSA_4096_SIGNATURE_HEX);

    try std.testing.expectError(
        Error.Tlz_Client_SignatureFailed,
        verifyRsa(public_raw, sig_bytes, "other content"),
    );
}

test "tlz: client, verifyRsa on a short signature fails the signature" {
    var public_buf: [600]u8 = undefined;
    const public_raw = try std.fmt.hexToBytes(&public_buf, RSA_4096_PUBLIC_HEX);
    const sig_bytes: [511]u8 = @splat(0x01);

    try std.testing.expectError(
        Error.Tlz_Client_SignatureFailed,
        verifyRsa(public_raw, &sig_bytes, RSA_4096_CONTENT),
    );
}

test "tlz: client, verifyRsa with a 1024-bit key is unsupported" {
    // SEQUENCE { INTEGER of 128 bytes, INTEGER 65537 }
    var public_raw: [139]u8 = @splat(0xff);
    @memcpy(public_raw[0..6], &[_]u8{ 0x30, 0x81, 0x88, 0x02, 0x81, 0x80 });
    @memcpy(public_raw[134..], &[_]u8{ 0x02, 0x03, 0x01, 0x00, 0x01 });
    const sig_bytes: [128]u8 = @splat(0x01);

    try std.testing.expectError(
        Error.Tlz_Client_UnsupportedSignatureScheme,
        verifyRsa(&public_raw, &sig_bytes, RSA_4096_CONTENT),
    );
}

test "tlz: client, verifyRsa with a 2041-bit key is malformed" {
    // SEQUENCE { INTEGER of 256 bytes with only the lowest bit of the first set, 65537 }
    var public_raw: [269]u8 = @splat(0xff);
    @memcpy(public_raw[0..8], &[_]u8{ 0x30, 0x82, 0x01, 0x09, 0x02, 0x82, 0x01, 0x00 });
    public_raw[8] = 0x01;
    @memcpy(public_raw[264..], &[_]u8{ 0x02, 0x03, 0x01, 0x00, 0x01 });
    const sig_bytes: [256]u8 = @splat(0x00);

    try std.testing.expectError(
        Error.Tlz_Client_CertificateMalformed,
        verifyRsa(&public_raw, &sig_bytes, RSA_4096_CONTENT),
    );
}

test "tlz: client, server name reaches the server" {
    var hello_buf: [512]u8 = undefined;

    const name = try sentName("example.com", &hello_buf);

    try std.testing.expectEqualStrings("example.com", name.?);
}

test "tlz: client, server name is sent without the trailing dot" {
    var hello_buf: [512]u8 = undefined;

    const name = try sentName("example.com.", &hello_buf);

    try std.testing.expectEqualStrings("example.com", name.?);
}

test "tlz: client, no server name sends no SNI" {
    var hello_buf: [512]u8 = undefined;

    try std.testing.expect(try sentName(null, &hello_buf) == null);
}

test "tlz: client, IP address sends no SNI" {
    var hello_buf: [512]u8 = undefined;

    for ([_][]const u8{ "127.0.0.1", "::1", "2001:db8::1" }) |address| {
        try std.testing.expect(try sentName(address, &hello_buf) == null);
    }
}

test "tlz: client, empty server name is HostMissing" {
    var hello_buf: [512]u8 = undefined;

    for ([_][]const u8{ "", "." }) |name| {
        try std.testing.expectError(
            Error.Tlz_Client_HostMissing,
            helloWithName(name, &hello_buf),
        );
    }
}

test "tlz: client, server name at MAX_HOST_LEN is sent" {
    var hello_buf: [512]u8 = undefined;
    const longest: [MAX_HOST_LEN]u8 = @splat('a');

    const name = try sentName(&longest, &hello_buf);

    try std.testing.expectEqualStrings(&longest, name.?);
}

test "tlz: client, server name past MAX_HOST_LEN is HostTooLong" {
    var hello_buf: [512]u8 = undefined;
    const too_long: [MAX_HOST_LEN + 1]u8 = @splat('a');

    try std.testing.expectError(
        Error.Tlz_Client_HostTooLong,
        helloWithName(&too_long, &hello_buf),
    );
}

test "tlz: client, start into a buffer one byte short is OutputTooSmall" {
    var hello_buf: [512]u8 = undefined;
    const opts: HandshakeOptions = .{
        .client_random = @splat(0x11),
        .ephemeral_secret = @splat(0x42),
        .server_name = "example.com",
        .alpn = &.{ .H2, .HTTP_1_1 },
    };
    const len = (try start(opts, &hello_buf)).client_hello.len;

    // The exact length fits, so the length is counted right
    _ = try start(opts, hello_buf[0..len]);

    try std.testing.expectError(
        Error.Tlz_Client_OutputTooSmall,
        start(opts, hello_buf[0 .. len - 1]),
    );
}

test "tlz: client, start without a name into a buffer one byte short is OutputTooSmall" {
    var hello_buf: [512]u8 = undefined;
    const len = (try helloWithName(null, &hello_buf)).len;

    _ = try helloWithName(null, hello_buf[0..len]);

    try std.testing.expectError(
        Error.Tlz_Client_OutputTooSmall,
        helloWithName(null, hello_buf[0 .. len - 1]),
    );
}

test "tlz: client, handshake against an OpenSSL RSA server" {
    if (comptime binding_mod.isBuilt(.OPENSSL)) {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        try tmp.dir.writeFile(std.testing.io, .{
            .sub_path = "cert.pem",
            .data = RSA_CERT_PEM,
        });
        try tmp.dir.writeFile(std.testing.io, .{
            .sub_path = "key.pem",
            .data = RSA_KEY_PEM,
        });
        var cert_path_buf: [128]u8 = undefined;
        var key_path_buf: [128]u8 = undefined;
        var ctx = try OpensslContext.init(std.testing.allocator, .{
            .cert_path = try tmpPath(&cert_path_buf, &tmp, "cert.pem"),
            .key_path = try tmpPath(&key_path_buf, &tmp, "key.pem"),
        });
        defer ctx.deinit();
        var server = try ctx.newConnection();
        defer server.deinit();

        var cert_buf: [1024]u8 = undefined;
        const cert_der = try pem.pemToDer(&cert_buf, RSA_CERT_PEM);
        var hello_buf: [512]u8 = undefined;
        var hello_rec: [600]u8 = undefined;
        var server_out: [4096]u8 = undefined;
        var finished_buf: [128]u8 = undefined;
        const started = try start(.{
            .client_random = @splat(0x11),
            .ephemeral_secret = @splat(0x42),
            .server_name = "localhost",
        }, &hello_buf);
        var state = started.state;

        const hello = helloRecord(&hello_rec, started.client_hello);
        const flight = try server.handshake(hello, &server_out);
        const finished = try finish(&state, flight, &finished_buf);
        try finished.verifyServerCert(cert_der, "localhost", NOW_SEC);

        _ = try server.handshake(finished.client_finished, &server_out);
        try std.testing.expect(server.handshakeDone());
    } else {
        return error.SkipZigTest;
    }
}

test "tlz: client, a server chain with its intermediate is trusted" {
    var leaf_buf: [512]u8 = undefined;
    var int_buf: [512]u8 = undefined;
    var root_buf: [512]u8 = undefined;
    const leaf = try std.fmt.hexToBytes(&leaf_buf, CHAIN_LEAF_HEX);
    const root = try std.fmt.hexToBytes(&root_buf, CHAIN_ROOT_HEX);
    var hello_buf: [512]u8 = undefined;
    var server_out: [4096]u8 = undefined;
    var finished_buf: [128]u8 = undefined;
    const started = try start(.{
        .client_random = @splat(0x11),
        .ephemeral_secret = @splat(0x42),
    }, &hello_buf);
    var state = started.state;
    var opts = try serverOptions(leaf, &.{});
    opts.intermediates_der = try std.fmt.hexToBytes(&int_buf, CHAIN_INT_HEX);
    const server = try connection.serverHandshake(opts, started.client_hello, &server_out);

    const finished = try finish(&state, server.to_send, &finished_buf);

    try std.testing.expectEqualSlices(u8, leaf, finished.serverCertDer());
    try finished.verifyServerCert(root, "localhost", NOW_SEC);
}

test "tlz: client, a server chain without its intermediate is an issuer mismatch" {
    var leaf_buf: [512]u8 = undefined;
    var root_buf: [512]u8 = undefined;
    const leaf = try std.fmt.hexToBytes(&leaf_buf, CHAIN_LEAF_HEX);
    const root = try std.fmt.hexToBytes(&root_buf, CHAIN_ROOT_HEX);
    var hello_buf: [512]u8 = undefined;
    var server_out: [4096]u8 = undefined;
    var finished_buf: [128]u8 = undefined;
    const started = try start(.{
        .client_random = @splat(0x11),
        .ephemeral_secret = @splat(0x42),
    }, &hello_buf);
    var state = started.state;
    const server = try connection.serverHandshake(
        try serverOptions(leaf, &.{}),
        started.client_hello,
        &server_out,
    );

    const finished = try finish(&state, server.to_send, &finished_buf);

    try std.testing.expectError(
        FinishResult.Error.Tlz_ClientFinishResult_CertificateIssuerMismatch,
        finished.verifyServerCert(root, "localhost", NOW_SEC),
    );
}

test "tlz: client, keepServerChain at MAX_SERVER_CHAIN_DER is kept" {
    var cert_der: [MAX_SERVER_CHAIN_DER]u8 = @splat(0);
    @memcpy(cert_der[0..2], &[_]u8{ 0x30, 0x82 });
    std.mem.writeInt(u16, cert_der[2..4], cert_der.len - 4, .big);
    var message_buf: [MAX_SERVER_CHAIN_DER + 64]u8 = undefined;
    const message = certificate.buildCertificate(&message_buf, &cert_der);
    var result = emptyResult();

    try keepServerChain(&result, message[4..]);

    try std.testing.expectEqualSlices(u8, &cert_der, result.serverCertDer());
}

test "tlz: client, keepServerChain past MAX_SERVER_CHAIN_DER is too large" {
    var cert_der: [MAX_SERVER_CHAIN_DER + 1]u8 = @splat(0);
    @memcpy(cert_der[0..2], &[_]u8{ 0x30, 0x82 });
    std.mem.writeInt(u16, cert_der[2..4], cert_der.len - 4, .big);
    var message_buf: [MAX_SERVER_CHAIN_DER + 64]u8 = undefined;
    const message = certificate.buildCertificate(&message_buf, &cert_der);
    var result = emptyResult();

    try std.testing.expectError(
        Error.Tlz_Client_CertificateTooLarge,
        keepServerChain(&result, message[4..]),
    );
}

test "tlz: client, keepServerChain with bytes after a certificate is malformed" {
    var message_buf: [64]u8 = undefined;
    const cert_der = [_]u8{ 0x30, 0x01, 0xaa, 0xbb };
    const message = certificate.buildCertificate(&message_buf, &cert_der);
    var result = emptyResult();

    try std.testing.expectError(
        Error.Tlz_Client_CertificateMalformed,
        keepServerChain(&result, message[4..]),
    );
}

test "tlz: client, keepServerChain with an empty certificate is malformed" {
    var message_buf: [64]u8 = undefined;
    const message = certificate.buildCertificate(&message_buf, "");
    var result = emptyResult();

    try std.testing.expectError(
        Error.Tlz_Client_CertificateMalformed,
        keepServerChain(&result, message[4..]),
    );
}

