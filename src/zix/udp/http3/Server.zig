//! ZIX Http3 Server
//!
//! ### file: src/zix/udp/http3/Server.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The HTTP/3 server record: the handler and the config, run validates them and
//! serves with the configured dispatch model.
//!
//! ### note:
//!
//! init never fails, every check is in run. QUIC has no cleartext mode, so run
//! needs config.tls.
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
const Config = @import("Config.zig");
const StaticCacheRegistry = @import("../../utils/static/StaticCacheRegistry.zig");
const async_model = @import("dispatch/async.zig");
const handler_mod = @import("handler.zig");
const log = @import("log.zig");

const HandlerFn = handler_mod.HandlerFn;

// --------------------------------------------------------- //
// Fields:

/// Server configuration, validated by run.
config: Config,
/// The application handler, a Router dispatch or a bare handler.
handler: HandlerFn,

const Self = @This();

// --------------------------------------------------------- //
// Private:

const IS_LINUX = builtin.target.os.tag == .linux;

const epoll_model = if (IS_LINUX) @import("dispatch/epoll.zig") else struct {};

const uring_model = if (IS_LINUX) @import("dispatch/uring.zig") else struct {};

/// Fail fast when public_dir is set but cannot be entered, instead of a 404
/// for every file at runtime.
fn gatePublicDir(config: Config) Error!void {
    if (config.public_dir.len == 0) return;

    const opened = std.Io.Dir.cwd().openDir(config.io, config.public_dir, .{});
    const dir = opened catch |err| switch (err) {
        error.FileNotFound => return Error.ZixHttp3_Server_PublicDirNotFound,
        error.NotDir => return Error.ZixHttp3_Server_PublicDirNotADirectory,
        else => return Error.ZixHttp3_Server_PublicDirUnreadable,
    };

    dir.close(config.io);
}

/// Install the process static cache when public_dir is set.
///
/// Note:
/// - HTTP/3 serves static bytes only from the cache, the pump reads them again
///   for every packet. Without the cache static serving stays off.
///
/// Return:
/// - bool (true when this call built the table and owns its shutdown)
fn installStaticCache(config: Config) bool {
    if (config.public_dir.len == 0) return false;

    const installed = StaticCacheRegistry.shared.install(
        config.public_dir_cache_max_entries,
        config.public_dir_cache_ttl_ms,
    ) catch |err| switch (err) {
        error.ZixUtils_StaticCacheRegistry_OutOfMemory,
        error.ZixUtils_StaticCacheRegistry_MapFailed,
        => {
            log.logSystem(
                config,
                .WARN,
                "the static cache could not be installed ({s}), static serving stays off",
                .{@errorName(err)},
            );

            return false;
        },
    };

    return switch (installed) {
        .INSTALLED => true,
        .DISABLED => {
            log.logSystem(
                config,
                .WARN,
                "public_dir is set but public_dir_cache_ttl_ms is 0, " ++
                    "so static serving stays off",
                .{},
            );

            return false;
        },
        .MISMATCHED => {
            log.logSystem(
                config,
                .WARN,
                "a static cache is already installed with different settings, keeping it",
                .{},
            );

            return false;
        },
        .ALREADY_INSTALLED => false,
    };
}

fn unsupported(config: Config) Error {
    log.logSystem(
        config,
        .ERROR,
        "{s} dispatch is not available for HTTP/3 here, use .ASYNC",
        .{@tagName(config.dispatch_model)},
    );

    return Error.ZixHttp3_Server_DispatchModelUnsupported;
}

fn runAsync(handler: HandlerFn, config: Config) Error!void {
    return async_model.run(handler, config) catch |err| switch (err) {
        error.ZixHttp3_Async_ResolveFailed => Error.ZixHttp3_Server_ResolveFailed,
        error.ZixHttp3_Async_BindFailed => Error.ZixHttp3_Server_BindFailed,
        error.ZixHttp3_Async_OutOfMemory => Error.ZixHttp3_Server_OutOfMemory,
    };
}

fn runEpoll(handler: HandlerFn, config: Config) Error!void {
    if (comptime !IS_LINUX) return unsupported(config);

    return epoll_model.run(handler, config) catch |err| switch (err) {
        error.ZixHttp3_Epoll_DispatchModelUnsupported,
        => Error.ZixHttp3_Server_DispatchModelUnsupported,
        error.ZixHttp3_Epoll_ResolveFailed => Error.ZixHttp3_Server_ResolveFailed,
        error.ZixHttp3_Epoll_ListenFailed => Error.ZixHttp3_Server_ListenFailed,
        error.ZixHttp3_Epoll_OutOfMemory => Error.ZixHttp3_Server_OutOfMemory,
        error.ZixHttp3_Epoll_SpawnFailed => Error.ZixHttp3_Server_SpawnFailed,
        error.ZixHttp3_Epoll_SetupFailed => Error.ZixHttp3_Server_SetupFailed,
    };
}

fn runUring(handler: HandlerFn, config: Config) Error!void {
    if (comptime !IS_LINUX) return unsupported(config);

    return uring_model.run(handler, config) catch |err| switch (err) {
        error.ZixHttp3_Uring_DispatchModelUnsupported,
        => Error.ZixHttp3_Server_DispatchModelUnsupported,
        error.ZixHttp3_Uring_ResolveFailed => Error.ZixHttp3_Server_ResolveFailed,
        error.ZixHttp3_Uring_ListenFailed => Error.ZixHttp3_Server_ListenFailed,
        error.ZixHttp3_Uring_OutOfMemory => Error.ZixHttp3_Server_OutOfMemory,
        error.ZixHttp3_Uring_SpawnFailed => Error.ZixHttp3_Server_SpawnFailed,
        error.ZixHttp3_Uring_SetupFailed => Error.ZixHttp3_Server_SetupFailed,
    };
}

// --------------------------------------------------------- //
// Public:

pub const Error = error {
    /// config.port is 0
    ZixHttp3_Server_PortNotConfigured,
    /// config.tls is null, QUIC has no cleartext mode
    ZixHttp3_Server_TlsRequired,
    /// The dispatch model is not available on this target
    ZixHttp3_Server_DispatchModelUnsupported,
    /// config.public_dir does not exist
    ZixHttp3_Server_PublicDirNotFound,
    /// config.public_dir is not a directory
    ZixHttp3_Server_PublicDirNotADirectory,
    /// config.public_dir cannot be opened (permission or other)
    ZixHttp3_Server_PublicDirUnreadable,
    /// E.Q.: error.ZixHttp3_Async_ResolveFailed
    ZixHttp3_Server_ResolveFailed,
    /// E.Q.: error.ZixHttp3_Async_BindFailed
    ZixHttp3_Server_BindFailed,
    /// E.Q.: error.ZixHttp3_Epoll_ListenFailed
    ZixHttp3_Server_ListenFailed,
    /// E.Q.: error.ZixHttp3_Async_OutOfMemory
    ZixHttp3_Server_OutOfMemory,
    /// E.Q.: error.ZixHttp3_Epoll_SpawnFailed
    ZixHttp3_Server_SpawnFailed,
    /// E.Q.: error.ZixHttp3_Epoll_SetupFailed
    ZixHttp3_Server_SetupFailed,
};

/// Keep the handler and the config. Validation happens in run.
///
/// Usage:
/// ```zig
/// const Routes = zix.Http3.Router(&[_]zix.Http3.Route{
///     .{
///         .path = "/",
///         .handler = home,
///     },
/// });
///
/// var server = zix.Http3.Server.init(Routes.dispatch, .{
///     .io = io,
///     .allocator = allocator,
///     .ip = "0.0.0.0",
///     .port = 8443,
///     .tls = &tls,
///     .dispatch_model = .EPOLL,
/// });
/// defer server.deinit();
///
/// try server.run();
/// ```
///
/// Param:
/// handler - HandlerFn (a Router dispatch or a bare handler)
/// config - Config (server configuration)
///
/// Return:
/// - Self
pub fn init(handler: HandlerFn, config: Config) Self {
    return .{
        .config = config,
        .handler = handler,
    };
}

/// Nothing to free: run owns every worker resource.
///
/// Return:
/// - void
pub fn deinit(self: *Self) void {
    _ = self;
}

/// Validate the config, install the static cache, and serve with the
/// configured dispatch model. Blocks until the workers stop.
///
/// Return:
/// - void when the workers stop cleanly
/// - Error.ZixHttp3_Server_PortNotConfigured when config.port is 0
/// - Error.ZixHttp3_Server_TlsRequired when config.tls is null
/// - Error.ZixHttp3_Server_DispatchModelUnsupported off Linux for .EPOLL and
///   .URING, and for .IOCP and .KQUEUE
/// - Error.ZixHttp3_Server_PublicDir* when config.public_dir cannot be entered
/// - the dispatch errors, translated (ResolveFailed, BindFailed, ListenFailed,
///   OutOfMemory, SpawnFailed, SetupFailed)
pub fn run(self: *const Self) Error!void {
    const config = self.config;
    if (config.port == 0) return Error.ZixHttp3_Server_PortNotConfigured;
    if (config.tls == null) return Error.ZixHttp3_Server_TlsRequired;

    switch (config.dispatch_model) {
        .ASYNC => {},
        .EPOLL, .URING => if (comptime !IS_LINUX) return unsupported(config),
        .IOCP, .KQUEUE => return unsupported(config),
    }

    try gatePublicDir(config);

    // Only the server that built the table closes it. A server that shares it
    // must not close files another server is still serving.
    const owns_static = installStaticCache(config);
    defer if (owns_static) StaticCacheRegistry.shared.shutdown(config.io);

    return switch (config.dispatch_model) {
        .ASYNC => runAsync(self.handler, config),
        .EPOLL => runEpoll(self.handler, config),
        .URING => runUring(self.handler, config),
        .IOCP, .KQUEUE => unsupported(config),
    };
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

const tlz = @import("tlz");
const Context = @import("Context.zig");
const DispatchModel = @import("../../shared/dispatch.zig").Model;
const Logger = @import("../../logger/Logger.zig");
const Request = @import("Request.zig");
const Response = @import("Response.zig");

fn testNoop(_: *const Request, _: *Response, _: *Context) anyerror!void {}

fn testConfig(model: DispatchModel) Config {
    return .{
        .io = std.testing.io,
        .allocator = std.testing.allocator,
        .ip = "127.0.0.1",
        .port = 9063,
        .dispatch_model = model,
    };
}

/// A server with a TLS context address. Only run's gates read it.
fn testServer(model: DispatchModel, ctx: *tlz.Context) Self {
    var config = testConfig(model);
    config.tls = ctx;

    return init(testNoop, config);
}

test "zix http3: Server, init stores its inputs" {
    const server = init(testNoop, testConfig(.EPOLL));

    try std.testing.expectEqual(@as(u16, 9063), server.config.port);
    try std.testing.expectEqual(DispatchModel.EPOLL, server.config.dispatch_model);
    try std.testing.expect(server.handler == testNoop);
}

test "zix http3: Server, run with port zero is PortNotConfigured" {
    var config = testConfig(.ASYNC);
    config.port = 0;
    const server = init(testNoop, config);

    try std.testing.expectError(Error.ZixHttp3_Server_PortNotConfigured, server.run());
}

test "zix http3: Server, run without TLS is TlsRequired" {
    const server = init(testNoop, testConfig(.ASYNC));

    try std.testing.expectError(Error.ZixHttp3_Server_TlsRequired, server.run());
}

test "zix http3: Server, IOCP is DispatchModelUnsupported" {
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();
    var ctx: tlz.Context = undefined;
    var server = testServer(.IOCP, &ctx);
    server.config.logger = &logger;

    try std.testing.expectError(Error.ZixHttp3_Server_DispatchModelUnsupported, server.run());
}

test "zix http3: Server, KQUEUE is DispatchModelUnsupported" {
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();
    var ctx: tlz.Context = undefined;
    var server = testServer(.KQUEUE, &ctx);
    server.config.logger = &logger;

    try std.testing.expectError(Error.ZixHttp3_Server_DispatchModelUnsupported, server.run());
}

test "zix http3: Server, a missing public_dir is PublicDirNotFound" {
    var ctx: tlz.Context = undefined;
    var server = testServer(.ASYNC, &ctx);
    server.config.public_dir = "no-such-public-dir-for-zix-tests";

    try std.testing.expectError(Error.ZixHttp3_Server_PublicDirNotFound, server.run());
}

test "zix http3: Server, a file as public_dir is PublicDirNotADirectory" {
    var ctx: tlz.Context = undefined;
    var server = testServer(.ASYNC, &ctx);
    server.config.public_dir = "build.zig";

    try std.testing.expectError(Error.ZixHttp3_Server_PublicDirNotADirectory, server.run());
}

test "zix http3: Server, a bad address is ResolveFailed" {
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();
    var ctx: tlz.Context = undefined;
    var server = testServer(.ASYNC, &ctx);
    server.config.ip = "not-an-ip";
    server.config.logger = &logger;

    try std.testing.expectError(Error.ZixHttp3_Server_ResolveFailed, server.run());
}

test "zix http3: Server, installStaticCache without public_dir owns nothing" {
    try std.testing.expect(!installStaticCache(testConfig(.ASYNC)));
}

test "zix http3: Server, installStaticCache with TTL 0 owns nothing" {
    var logger = try Logger.init(std.testing.allocator, .{});
    defer logger.deinit();
    var config = testConfig(.ASYNC);
    config.public_dir = "src";
    config.logger = &logger;

    try std.testing.expect(!installStaticCache(config));
}

