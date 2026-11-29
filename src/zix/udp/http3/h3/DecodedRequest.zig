//! ZIX Http3 h3 DecodedRequest
//!
//! ### file: src/zix/udp/http3/h3/DecodedRequest.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! A decoded request line, its accept-encoding, and its body, as views into the
//! bytes it was decoded from.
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

// --------------------------------------------------------- //
// Fields:

/// The :method value.
method: []const u8,
/// The :path value, Huffman coded when `path_huffman`.
path: []const u8,
/// True when :path is still Huffman coded, the serve path expands it.
path_huffman: bool = false,
/// The accept-encoding value, empty when absent.
accept_encoding: []const u8 = "",
/// True when accept-encoding is still Huffman coded.
accept_encoding_huffman: bool = false,
/// The request body, empty when none. `decodeAssembledRequest` joins every DATA
/// frame into it, the read-only decodes carry the first frame only.
body: []const u8 = "",
/// Every DATA byte the stream carried. Above `body.len` when a split body could
/// not be joined.
body_received: u64 = 0,
/// True when `body` is the whole body: the walk read every frame, every counted
/// byte is in `body`, and the stream ended at offset 0.
body_complete: bool = false,

const Self = @This();

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix http3 h3: DecodedRequest, defaults to an empty unfinished body" {
    const decoded: Self = .{
        .method = "GET",
        .path = "/",
    };

    try std.testing.expectEqualStrings("GET", decoded.method);
    try std.testing.expectEqual(@as(usize, 0), decoded.body.len);
    try std.testing.expect(!decoded.body_complete);
    try std.testing.expect(!decoded.path_huffman);
}

