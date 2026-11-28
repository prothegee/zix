//! ZIX Http3 clock
//!
//! ### file: src/zix/udp/http3/clock.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! The two clocks the HTTP/3 engine reads: wall time for the access record,
//! monotonic microseconds for RTT samples and loss deadlines.
//!
//! ### note:
//!
//! n/a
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

// --------------------------------------------------------- //
// Private:

const OS = builtin.target.os.tag;

/// Nanoseconds of a POSIX clock, 0 when the read fails.
fn posixClockNs(clock_id: std.posix.clockid_t) u64 {
    var spec: std.posix.timespec = undefined;
    const rc = std.posix.system.clock_gettime(clock_id, &spec);
    switch (std.posix.errno(rc)) {
        .SUCCESS => {},
        else => return 0,
    }

    if (spec.sec < 0 or spec.nsec < 0) return 0;

    return @as(u64, @intCast(spec.sec)) * std.time.ns_per_s +
        @as(u64, @intCast(spec.nsec));
}

/// Windows wall clock: FILETIME ticks since 1601, moved to the Unix epoch.
fn windowsWallNs() u64 {
    const epoch_ns: i96 = @as(i96, std.time.epoch.windows) * std.time.ns_per_s;
    const filetime_ns: i96 =
        @as(i96, std.os.windows.ntdll.RtlGetSystemTimePrecise()) * 100;
    const total = filetime_ns + epoch_ns;

    return if (total > 0) @intCast(total) else 0;
}

/// Windows monotonic clock in microseconds, from the performance counter.
fn windowsMonotonicUs() u64 {
    const ntdll = std.os.windows.ntdll;

    var frequency: std.os.windows.LARGE_INTEGER = undefined;
    if (!ntdll.RtlQueryPerformanceFrequency(&frequency).toBool()) return 0;

    var counter: std.os.windows.LARGE_INTEGER = undefined;
    if (!ntdll.RtlQueryPerformanceCounter(&counter).toBool()) return 0;

    if (frequency <= 0 or counter < 0) return 0;

    const freq: u64 = @intCast(frequency);
    const ticks: u64 = @intCast(counter);

    return (ticks / freq) * std.time.us_per_s + (ticks % freq) * std.time.us_per_s / freq;
}

// --------------------------------------------------------- //
// Public:

/// Current wall-clock time in nanoseconds since the Unix epoch.
///
/// Return:
/// - u64 (nanoseconds, 0 when the clock cannot be read)
pub fn wallClockNs() u64 {
    if (comptime OS == .windows) return windowsWallNs();

    return posixClockNs(.REALTIME);
}

/// Current monotonic time in microseconds, from an unspecified start.
///
/// Note:
/// - Monotonic, so a system time step never corrupts an RTT sample or a loss
///   deadline.
///
/// Return:
/// - u64 (microseconds, 0 when the clock cannot be read)
pub fn nowUs() u64 {
    if (comptime OS == .windows) return windowsMonotonicUs();

    return posixClockNs(.MONOTONIC) / std.time.ns_per_us;
}

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

/// 2020-01-01T00:00:00Z in nanoseconds, a floor any live clock is past.
const TEST_2020_NS: u64 = 1_577_836_800 * std.time.ns_per_s;

test "zix http3: clock, wallClockNs is past 2020" {
    try std.testing.expect(wallClockNs() > TEST_2020_NS);
}

test "zix http3: clock, nowUs is non-decreasing" {
    const first = nowUs();
    const second = nowUs();

    try std.testing.expect(first > 0);
    try std.testing.expect(second >= first);
}

test "zix http3: clock, nowUs advances across a sleep" {
    const before = nowUs();
    try std.testing.io.sleep(.fromMilliseconds(20), .awake);

    try std.testing.expect(nowUs() >= before + 10_000);
}

