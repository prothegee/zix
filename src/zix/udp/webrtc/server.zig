//! ZIX Webrtc server
//!
//! ### file: src/zix/udp/webrtc/server.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The WebRTC server: takes a handler and a config, checks the config, and runs the chosen
//! dispatch model.
//!
//! ### note:
//!
//! The handler is comptime, so it is part of the server type and no handler can be added later.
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
const builtin = @import("builtin");
const HandlerFn = @import("handler.zig").HandlerFn;
const ServerConfig = @import("ServerConfig.zig");
const async_model = @import("dispatch/async.zig");
const ice_credentials = @import("ice/credentials.zig");
const log = @import("log.zig");
const options = @import("dispatch/options.zig");

// --------------------------------------------------------- //
// Private:

const IS_LINUX = builtin.target.os.tag == .linux;

/// The .EPOLL module, or an empty one off Linux where it is never used.
const epoll_model = if (IS_LINUX) @import("dispatch/epoll.zig") else struct {};

/// The .URING module, or an empty one off Linux where it is never used.
const uring_model = if (IS_LINUX) @import("dispatch/uring.zig") else struct {};

/// Log and return the unsupported model error.
fn unsupported(config: ServerConfig) Error {
    log.logSystem(
        config,
        .ERROR,
        "{s} dispatch is not available for WebRTC here, use .ASYNC",
        .{@tagName(config.dispatch_model)},
    );

    return Error.ZixWebrtc_Server_DispatchModelUnsupported;
}

/// Map an .ASYNC error onto the same condition of this module.
fn asyncError(err: async_model.Error) Error {
    @branchHint(.cold);

    return switch (err) {
        error.ZixWebrtc_Async_ParseFailed => Error.ZixWebrtc_Server_ParseFailed,
        error.ZixWebrtc_Async_SocketFailed => Error.ZixWebrtc_Server_SocketFailed,
        error.ZixWebrtc_Async_ReusePortFailed => Error.ZixWebrtc_Server_ReusePortFailed,
        error.ZixWebrtc_Async_BindFailed => Error.ZixWebrtc_Server_BindFailed,
        error.ZixWebrtc_Async_OutOfMemory => Error.ZixWebrtc_Server_OutOfMemory,
        error.ZixWebrtc_Async_SendFailed => Error.ZixWebrtc_Server_SendFailed,
        error.ZixWebrtc_Async_NoSigningKey => Error.ZixWebrtc_Server_UnsupportedCertificateKey,
        error.ZixWebrtc_Async_PollFailed => Error.ZixWebrtc_Server_PollFailed,
        error.ZixWebrtc_Async_PollUnsupported => Error.ZixWebrtc_Server_PollUnsupported,
    };
}

/// Run the .EPOLL model, its errors mapped into this module's set.
fn runEpoll(comptime handler: HandlerFn, config: ServerConfig) Error!void {
    if (comptime !IS_LINUX) return unsupported(config);

    return epoll_model.run(handler, config) catch |err| switch (err) {
        error.ZixWebrtc_Epoll_DispatchModelUnsupported => {
            return Error.ZixWebrtc_Server_DispatchModelUnsupported;
        },
        error.ZixWebrtc_Epoll_ParseFailed => Error.ZixWebrtc_Server_ParseFailed,
        error.ZixWebrtc_Epoll_SocketFailed => Error.ZixWebrtc_Server_SocketFailed,
        error.ZixWebrtc_Epoll_ReusePortFailed => Error.ZixWebrtc_Server_ReusePortFailed,
        error.ZixWebrtc_Epoll_BindFailed => Error.ZixWebrtc_Server_BindFailed,
        error.ZixWebrtc_Epoll_OutOfMemory => Error.ZixWebrtc_Server_OutOfMemory,
        error.ZixWebrtc_Epoll_SpawnFailed => Error.ZixWebrtc_Server_SpawnFailed,
        error.ZixWebrtc_Epoll_SetupFailed => Error.ZixWebrtc_Server_SetupFailed,
    };
}

/// Run the .URING model, its errors mapped into this module's set.
fn runUring(comptime handler: HandlerFn, config: ServerConfig) Error!void {
    if (comptime !IS_LINUX) return unsupported(config);

    return uring_model.run(handler, config) catch |err| switch (err) {
        error.ZixWebrtc_Uring_DispatchModelUnsupported => {
            return Error.ZixWebrtc_Server_DispatchModelUnsupported;
        },
        error.ZixWebrtc_Uring_ParseFailed => Error.ZixWebrtc_Server_ParseFailed,
        error.ZixWebrtc_Uring_SocketFailed => Error.ZixWebrtc_Server_SocketFailed,
        error.ZixWebrtc_Uring_ReusePortFailed => Error.ZixWebrtc_Server_ReusePortFailed,
        error.ZixWebrtc_Uring_BindFailed => Error.ZixWebrtc_Server_BindFailed,
        error.ZixWebrtc_Uring_OutOfMemory => Error.ZixWebrtc_Server_OutOfMemory,
        error.ZixWebrtc_Uring_SpawnFailed => Error.ZixWebrtc_Server_SpawnFailed,
        error.ZixWebrtc_Uring_SetupFailed => Error.ZixWebrtc_Server_SetupFailed,
    };
}

/// Refuse a config that cannot serve, before anything binds.
fn validate(config: ServerConfig) Error!void {
    if (config.port == 0) return Error.ZixWebrtc_Server_PortNotConfigured;

    if (config.ice_ufrag.len == 0 or config.ice_password.len == 0) {
        log.logSystem(
            config,
            .ERROR,
            "ice_ufrag and ice_password must both be set to verify a peer's checks",
            .{},
        );

        return Error.ZixWebrtc_Server_IceCredentialsRequired;
    }

    // A password below the RFC length is a weak key, and its length is the only thing to check.
    const local: ice_credentials.Credentials = .{
        .ufrag = config.ice_ufrag,
        .password = config.ice_password,
    };
    local.validate() catch |err| {
        log.logSystem(config, .ERROR, "ice credentials rejected: {s}", .{@errorName(err)});

        return Error.ZixWebrtc_Server_IceCredentialsInvalid;
    };

    if (config.tls == null) {
        log.logSystem(
            config,
            .ERROR,
            "a tls context is required, webrtc has no cleartext mode",
            .{},
        );

        return Error.ZixWebrtc_Server_TlsRequired;
    }

    // The one DTLS 1.2 suite here is ECDHE-ECDSA (RFC 5289).
    if (options.ecdsaKey(config) == null) {
        log.logSystem(config, .ERROR, "the certificate key must be ecdsa p-256", .{});

        return Error.ZixWebrtc_Server_UnsupportedCertificateKey;
    }
}

/// The server record bound to handler.
fn Bound(comptime handler: HandlerFn) type {
    return struct {
        config: ServerConfig,

        const Self = @This();

        /// No-op: run() releases its sockets, peers, and workers itself.
        pub fn deinit(self: *Self) void {
            _ = self;
        }

        /// Bind and serve on the configured dispatch model.
        ///
        /// Note:
        /// - .ASYNC returns once config.io cancels it. .EPOLL and .URING serve until the process
        ///   ends.
        /// - The checks run in the order of the error list, and all of them before a bind.
        ///
        /// Return:
        /// - void when the serve loop ends
        /// - Error.ZixWebrtc_Server_PortNotConfigured when config.port is 0
        /// - Error.ZixWebrtc_Server_IceCredentialsRequired when the ufrag or password is empty
        /// - Error.ZixWebrtc_Server_IceCredentialsInvalid when either breaks RFC 8445 5.3
        /// - Error.ZixWebrtc_Server_TlsRequired when config.tls is null
        /// - Error.ZixWebrtc_Server_UnsupportedCertificateKey when the key is not ECDSA P-256
        /// - Error.ZixWebrtc_Server_DispatchModelUnsupported for .IOCP, .KQUEUE, or .EPOLL and
        ///   .URING off Linux
        /// - Error.ZixWebrtc_Server_PollUnsupported for .ASYNC on Windows
        /// - Another member of Error when the bind, an allocation, or a worker fails
        pub fn run(self: *const Self) Error!void {
            try validate(self.config);

            return switch (self.config.dispatch_model) {
                .ASYNC => async_model.run(
                    handler,
                    self.config,
                ) catch |err| return asyncError(err),
                .EPOLL => runEpoll(handler, self.config),
                .URING => runUring(handler, self.config),
                .IOCP,
                .KQUEUE,
                => unsupported(self.config),
            };
        }
    };
}

// --------------------------------------------------------- //
// Public:

pub const Error = error{
    /// config.port is 0
    ZixWebrtc_Server_PortNotConfigured,
    /// The ICE ufrag or password is empty
    ZixWebrtc_Server_IceCredentialsRequired,
    /// The ICE ufrag or password breaks the RFC 8445 5.3 length or alphabet rules
    ZixWebrtc_Server_IceCredentialsInvalid,
    /// config.tls is null, WebRTC has no cleartext mode
    ZixWebrtc_Server_TlsRequired,
    /// The certificate key is not ECDSA P-256
    /// E.Q.: error.ZixWebrtc_Async_NoSigningKey
    ZixWebrtc_Server_UnsupportedCertificateKey,
    /// The dispatch model cannot run here
    /// E.Q.: error.ZixWebrtc_Epoll_DispatchModelUnsupported,
    /// error.ZixWebrtc_Uring_DispatchModelUnsupported
    ZixWebrtc_Server_DispatchModelUnsupported,
    /// E.Q.: error.ZixWebrtc_Async_ParseFailed, error.ZixWebrtc_Epoll_ParseFailed,
    /// error.ZixWebrtc_Uring_ParseFailed
    ZixWebrtc_Server_ParseFailed,
    /// E.Q.: error.ZixWebrtc_Async_SocketFailed, error.ZixWebrtc_Epoll_SocketFailed,
    /// error.ZixWebrtc_Uring_SocketFailed
    ZixWebrtc_Server_SocketFailed,
    /// E.Q.: error.ZixWebrtc_Async_ReusePortFailed, error.ZixWebrtc_Epoll_ReusePortFailed,
    /// error.ZixWebrtc_Uring_ReusePortFailed
    ZixWebrtc_Server_ReusePortFailed,
    /// E.Q.: error.ZixWebrtc_Async_BindFailed, error.ZixWebrtc_Epoll_BindFailed,
    /// error.ZixWebrtc_Uring_BindFailed
    ZixWebrtc_Server_BindFailed,
    /// E.Q.: error.ZixWebrtc_Async_OutOfMemory, error.ZixWebrtc_Epoll_OutOfMemory,
    /// error.ZixWebrtc_Uring_OutOfMemory
    ZixWebrtc_Server_OutOfMemory,
    /// E.Q.: error.ZixWebrtc_Epoll_SpawnFailed, error.ZixWebrtc_Uring_SpawnFailed
    ZixWebrtc_Server_SpawnFailed,
    /// E.Q.: error.ZixWebrtc_Epoll_SetupFailed, error.ZixWebrtc_Uring_SetupFailed
    ZixWebrtc_Server_SetupFailed,
    /// E.Q.: error.ZixWebrtc_Async_SendFailed
    ZixWebrtc_Server_SendFailed,
    /// E.Q.: error.ZixWebrtc_Async_PollFailed
    ZixWebrtc_Server_PollFailed,
    /// E.Q.: error.ZixWebrtc_Async_PollUnsupported
    ZixWebrtc_Server_PollUnsupported,
};

/// The WebRTC server.
///
/// Usage:
/// ```zig
/// fn onEvent(event: zix.Webrtc.Event, ctx: *zix.Webrtc.Context) !void {
///     switch (event) {
///         .MESSAGE => |message| {
///             try ctx.send(message.channel, message.kind, message.payload);
///         },
///         else => {},
///     }
/// }
///
/// var server = zix.Webrtc.Server.init(onEvent, .{
///     .io = io,
///     .allocator = allocator,
///     .ip = "0.0.0.0",
///     .port = 9083,
///     .dispatch_model = .ASYNC,
///     .ice_ufrag = "zixufrag",
///     .ice_password = "zixpasswordxxxxxxxxxxx",
///     .peer_ice_ufrag = "peerufrag",
///     .tls = &tls,
/// });
/// defer server.deinit();
///
/// try server.run();
/// ```
pub const Server = struct {
    /// Create a server. run() checks the config.
    ///
    /// Param:
    /// handler - comptime HandlerFn (one call per event)
    /// config - ServerConfig
    ///
    /// Return:
    /// - Bound(handler) (the record with run and deinit)
    pub fn init(comptime handler: HandlerFn, config: ServerConfig) Bound(handler) {
        return .{
            .config = config,
        };
    }
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const Logger = @import("../../logger/Logger.zig");
const TestPeer = @import("dispatch/TestPeer.zig");
const test_support = @import("dispatch/test_support.zig");

const TEST_PORT: u16 = 19097;

/// Run a server on config with a silent logger and expect it to refuse.
fn testRefused(expected: Error, config: ServerConfig) !void {
    var logger = try Logger.init(std.testing.allocator, .{ .console = .OFF });
    defer logger.deinit();

    var quiet = config;
    quiet.logger = &logger;

    var server = Server.init(test_support.noopHandler, quiet);
    defer server.deinit();

    try std.testing.expectError(expected, server.run());
}

fn testServe(config: ServerConfig) Error!void {
    const server = Server.init(test_support.echoHandler, config);

    return server.run();
}

test "zix webrtc: server, run with port 0 is refused" {
    var tls = try test_support.tlsContext();

    try testRefused(
        Error.ZixWebrtc_Server_PortNotConfigured,
        test_support.serverConfig(&tls, 0),
    );
}

test "zix webrtc: server, run with an empty ufrag is refused" {
    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, TEST_PORT);
    config.ice_ufrag = "";

    try testRefused(Error.ZixWebrtc_Server_IceCredentialsRequired, config);
}

test "zix webrtc: server, run with an empty password is refused" {
    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, TEST_PORT);
    config.ice_password = "";

    try testRefused(Error.ZixWebrtc_Server_IceCredentialsRequired, config);
}

test "zix webrtc: server, run with a 21 character password is refused" {
    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, TEST_PORT);
    config.ice_password = "zixlocalpasswordaaaaa";

    try testRefused(Error.ZixWebrtc_Server_IceCredentialsInvalid, config);
}

test "zix webrtc: server, run without a tls context is refused" {
    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, TEST_PORT);
    config.tls = null;

    try testRefused(Error.ZixWebrtc_Server_TlsRequired, config);
}

test "zix webrtc: server, run with an ed25519 key is refused" {
    var tls = try test_support.tlsContext();
    tls.signing_key = .{
        .ed25519 = try std.crypto.sign.Ed25519.KeyPair.generateDeterministic(@splat(0x31)),
    };

    try testRefused(
        Error.ZixWebrtc_Server_UnsupportedCertificateKey,
        test_support.serverConfig(&tls, TEST_PORT),
    );
}

test "zix webrtc: server, run with a model of another system is refused" {
    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, TEST_PORT);

    config.dispatch_model = .IOCP;
    try testRefused(Error.ZixWebrtc_Server_DispatchModelUnsupported, config);

    config.dispatch_model = .KQUEUE;
    try testRefused(Error.ZixWebrtc_Server_DispatchModelUnsupported, config);

    if (comptime IS_LINUX) return;

    config.dispatch_model = .EPOLL;
    try testRefused(Error.ZixWebrtc_Server_DispatchModelUnsupported, config);

    config.dispatch_model = .URING;
    try testRefused(Error.ZixWebrtc_Server_DispatchModelUnsupported, config);
}

test "zix webrtc: server, the config is checked before the model" {
    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, 0);
    config.dispatch_model = .IOCP;

    try testRefused(Error.ZixWebrtc_Server_PortNotConfigured, config);
}

test "zix webrtc: server, run serves a session until it is canceled" {
    if (comptime builtin.target.os.tag == .windows) return error.SkipZigTest;

    var logger = try Logger.init(std.testing.allocator, .{ .console = .OFF });
    defer logger.deinit();

    var tls = try test_support.tlsContext();
    var config = test_support.serverConfig(&tls, TEST_PORT);
    config.logger = &logger;

    var serving = try std.testing.io.concurrent(testServe, .{config});
    errdefer serving.cancel(std.testing.io) catch |err| switch (err) {
        // The test already failed with its own error.
        else => {},
    };

    var peer = try TestPeer.init(test_support.PEER_UFRAG);
    defer peer.deinit();

    try peer.roundTrip(TEST_PORT, "through the server");
    try std.testing.expectEqualStrings("through the server", peer.heard());

    try serving.cancel(std.testing.io);
}

