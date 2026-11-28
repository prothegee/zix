//! ZIX fix msg_type
//!
//! ### file: src/zix/tcp/fix/msg_type.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! FIX MsgType (tag 35) values for FIX 4.0 through 4.4, exported as
//! zix.Fix.MsgType.
//!
//! ### note:
//!
//! Names keep the FIX spec spelling, the standard-name exception to
//! SCREAM_CASE. The session values are answered by the engine, do not route
//! them.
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
// Public:

// Session.

pub const Heartbeat: []const u8 = "0";
pub const TestRequest: []const u8 = "1";
pub const ResendRequest: []const u8 = "2";
pub const Reject: []const u8 = "3";
pub const SequenceReset: []const u8 = "4";
pub const Logout: []const u8 = "5";
pub const Logon: []const u8 = "A";

// Application, FIX 4.0 and 4.1.

pub const IOI: []const u8 = "C";
pub const NewOrderSingle: []const u8 = "D";
pub const NewOrderList: []const u8 = "E";
pub const OrderCancelRequest: []const u8 = "F";
pub const OrderCancelReplaceRequest: []const u8 = "G";
pub const OrderStatusRequest: []const u8 = "H";
pub const Allocation: []const u8 = "J";
pub const ListCancelRequest: []const u8 = "K";
pub const ListExecute: []const u8 = "L";
pub const ListStatusRequest: []const u8 = "M";
pub const ListStatus: []const u8 = "N";
pub const AllocationACK: []const u8 = "P";
pub const Quote: []const u8 = "S";
pub const IOIAcknowledgement: []const u8 = "6";
pub const ExecutionReport: []const u8 = "8";
pub const OrderCancelReject: []const u8 = "9";

// Application, FIX 4.2.

pub const QuoteRequest: []const u8 = "R";
pub const SettlementInstructions: []const u8 = "T";
pub const MarketDataRequest: []const u8 = "V";
pub const MarketDataSnapshot: []const u8 = "W";
pub const MarketDataIncremental: []const u8 = "X";
pub const MarketDataRequestReject: []const u8 = "Y";
pub const BusinessMessageReject: []const u8 = "j";

// Application, FIX 4.3.

pub const QuoteCancel: []const u8 = "Z";
pub const QuoteStatusRequest: []const u8 = "a";
pub const MassQuoteAcknowledgement: []const u8 = "b";
pub const SecurityDefinitionRequest: []const u8 = "c";
pub const SecurityDefinition: []const u8 = "d";
pub const SecurityStatusRequest: []const u8 = "e";
pub const SecurityStatus: []const u8 = "f";
pub const TradingSessionStatusRequest: []const u8 = "g";
pub const TradingSessionStatus: []const u8 = "h";
pub const MassQuote: []const u8 = "i";

// Application, FIX 4.4 (two characters).

pub const TradeCaptureReport: []const u8 = "AE";
pub const OrderMassStatusRequest: []const u8 = "AF";
pub const QuoteRequestReject: []const u8 = "AG";
pub const RFQRequest: []const u8 = "AH";

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix fix: msg_type, session values follow the FIX spec" {
    try std.testing.expectEqualStrings("0", Heartbeat);
    try std.testing.expectEqualStrings("1", TestRequest);
    try std.testing.expectEqualStrings("2", ResendRequest);
    try std.testing.expectEqualStrings("3", Reject);
    try std.testing.expectEqualStrings("4", SequenceReset);
    try std.testing.expectEqualStrings("5", Logout);
    try std.testing.expectEqualStrings("A", Logon);
}

test "zix fix: msg_type, FIX 4.0 values follow the FIX spec" {
    try std.testing.expectEqualStrings("C", IOI);
    try std.testing.expectEqualStrings("D", NewOrderSingle);
    try std.testing.expectEqualStrings("F", OrderCancelRequest);
    try std.testing.expectEqualStrings("G", OrderCancelReplaceRequest);
    try std.testing.expectEqualStrings("8", ExecutionReport);
    try std.testing.expectEqualStrings("9", OrderCancelReject);
}

test "zix fix: msg_type, FIX 4.2 values follow the FIX spec" {
    try std.testing.expectEqualStrings("R", QuoteRequest);
    try std.testing.expectEqualStrings("V", MarketDataRequest);
    try std.testing.expectEqualStrings("W", MarketDataSnapshot);
    try std.testing.expectEqualStrings("j", BusinessMessageReject);
}

test "zix fix: msg_type, FIX 4.3 values follow the FIX spec" {
    try std.testing.expectEqualStrings("Z", QuoteCancel);
    try std.testing.expectEqualStrings("d", SecurityDefinition);
    try std.testing.expectEqualStrings("i", MassQuote);
}

test "zix fix: msg_type, FIX 4.4 values are two characters" {
    try std.testing.expectEqualStrings("AE", TradeCaptureReport);
    try std.testing.expectEqualStrings("AF", OrderMassStatusRequest);
    try std.testing.expectEqualStrings("AG", QuoteRequestReject);
    try std.testing.expectEqualStrings("AH", RFQRequest);
}

