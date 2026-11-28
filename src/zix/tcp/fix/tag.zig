//! ZIX fix tag
//!
//! ### file: src/zix/tcp/fix/tag.zig
//!
//! ### author: Prana Ron
//!
//! ---------------------------------------------------------
//!
//! ### brief:
//!
//! FIX 4.x standard tag numbers, the number left of `=` in each field.
//!
//! ### note:
//!
//! Members are PascalCase on purpose: they keep the FIX spec spelling
//! (ClOrdID, MsgSeqNum, HeartBtInt). The enum is non-exhaustive, so a custom or
//! extension tag still parses through @enumFromInt.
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

/// FIX tag number of one field.
pub const Tag = enum(u16) {
    Account = 1,
    AvgPx = 6,
    BeginString = 8,
    BodyLength = 9,
    CheckSum = 10,
    ClOrdID = 11,
    CumQty = 14,
    Currency = 15,
    ExecID = 17,
    ExecTransType = 20,
    HandlInst = 21,
    SecurityIDSource = 22,
    LastPx = 31,
    LastShares = 32,
    MsgSeqNum = 34,
    MsgType = 35,
    OrderID = 37,
    OrderQty = 38,
    OrdStatus = 39,
    OrdType = 40,
    OrigClOrdID = 41,
    PossDupFlag = 43,
    Price = 44,
    RefSeqNum = 45,
    SecurityID = 48,
    SenderCompID = 49,
    SenderSubID = 50,
    SendingTime = 52,
    Side = 54,
    Symbol = 55,
    TargetCompID = 56,
    TargetSubID = 57,
    Text = 58,
    TimeInForce = 59,
    TransactTime = 60,
    TradeDate = 75,
    PossResend = 97,
    EncryptMethod = 98,
    StopPx = 99,
    ExDestination = 100,
    HeartBtInt = 108,
    TestReqID = 112,
    OrigSendingTime = 122,
    GapFillFlag = 123,
    NoRelatedSym = 146,
    ExecType = 150,
    LeavesQty = 151,
    SecurityType = 167,
    MaturityMonthYear = 200,
    SecurityExchange = 207,
    NoMDEntries = 268,
    LastMsgSeqNumProcessed = 369,
    NoPartyIDs = 453,
    NoUnderlyings = 539,
    NoLegs = 555,
    _,
};

// --------------------------------------------------------- //
// --------------------------------------------------------- //
// Test:

test "zix fix: tag, header values follow the FIX spec" {
    try std.testing.expectEqual(@as(u16, 8), @intFromEnum(Tag.BeginString));
    try std.testing.expectEqual(@as(u16, 9), @intFromEnum(Tag.BodyLength));
    try std.testing.expectEqual(@as(u16, 34), @intFromEnum(Tag.MsgSeqNum));
    try std.testing.expectEqual(@as(u16, 35), @intFromEnum(Tag.MsgType));
    try std.testing.expectEqual(@as(u16, 49), @intFromEnum(Tag.SenderCompID));
    try std.testing.expectEqual(@as(u16, 52), @intFromEnum(Tag.SendingTime));
    try std.testing.expectEqual(@as(u16, 56), @intFromEnum(Tag.TargetCompID));
}

test "zix fix: tag, trailer value follows the FIX spec" {
    try std.testing.expectEqual(@as(u16, 10), @intFromEnum(Tag.CheckSum));
}

test "zix fix: tag, session values follow the FIX spec" {
    try std.testing.expectEqual(@as(u16, 45), @intFromEnum(Tag.RefSeqNum));
    try std.testing.expectEqual(@as(u16, 58), @intFromEnum(Tag.Text));
    try std.testing.expectEqual(@as(u16, 98), @intFromEnum(Tag.EncryptMethod));
    try std.testing.expectEqual(@as(u16, 108), @intFromEnum(Tag.HeartBtInt));
    try std.testing.expectEqual(@as(u16, 112), @intFromEnum(Tag.TestReqID));
}

test "zix fix: tag, highest listed value is NoLegs" {
    try std.testing.expectEqual(@as(u16, 555), @intFromEnum(Tag.NoLegs));
}

test "zix fix: tag, unlisted value round trips" {
    const custom: Tag = @enumFromInt(5001);

    try std.testing.expectEqual(@as(u16, 5001), @intFromEnum(custom));
}

