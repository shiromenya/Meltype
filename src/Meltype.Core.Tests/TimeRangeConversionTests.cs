// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

using Meltype.Input;
using Meltype.Learning;
using static Meltype.DevTools.TypingHarness;

namespace Meltype.Tests;

public static class TimeRangeConversionTests
{
    [Fact]
    public static void ColonTimeRange_OffersFormattedRangeAndDuration()
    {
        var history = new ConversionHistory(null);
        var k = new Keyboard(history: history);
        k.Type("14:35-15:10");
        k.Press(VirtualKeys.Convert);
        var candidates = k.Host.View!.Candidates;
        Assert.Equal("14:35〜15:10 (35分)", candidates[0]);
        Assert.Equal("14:35→15:10 (35分)", candidates[1]);
        Assert.Equal("14:35〜15:10", candidates[2]);
        Assert.Equal("14:35→15:10", candidates[3]);
        Assert.Equal("35分", candidates[4]);
        Assert.Equal("14:35-15:10", candidates[5]);
        k.Press(VirtualKeys.Return);
        Assert.Equal("14:35〜15:10 (35分)", k.Host.Document);
        Assert.Null(history.Get("14:35-15:10"));

        // 日をまたぐ時刻範囲 (23:30〜00:15 = 45分) と 24:00 終了 (23:00〜24:00 = 1時間)
        var wrap = new Keyboard();
        wrap.Type("23:30-0:15");
        wrap.Press(VirtualKeys.Convert);
        Assert.Equal("23:30〜00:15 (45分)", wrap.Host.View!.Candidates[0]);

        var midnight = new Keyboard();
        midnight.Type("23:00~24:00");
        midnight.Press(VirtualKeys.Convert);
        Assert.Equal("23:00〜24:00 (1時間)", midnight.Host.View!.Candidates[0]);

        // 時間＋分の形式 (09:05〜10:30 = 1時間25分)
        var hm = new Keyboard();
        hm.Type("9:05-10:30");
        hm.Press(VirtualKeys.Convert);
        Assert.Equal("09:05〜10:30 (1時間25分)", hm.Host.View!.Candidates[0]);
    }

    [Fact]
    public static void CompactFourDigitRange_CoexistsWithCalculatorAndTildePutsTimeFirst()
    {
        // ハイフン区切り 1435-1510 は計算機が ON のとき計算結果の後ろに時刻範囲を並べる
        var calc = new Keyboard { CalculatorCandidates = true };
        calc.Type("1435-1510");
        calc.Press(VirtualKeys.Convert);
        var calcCandidates = calc.Host.View!.Candidates;
        Assert.Equal("1435-1510", calcCandidates[0]);
        Assert.Equal("-75", calcCandidates[1]);
        Assert.Contains("14:35〜15:10 (35分)", calcCandidates);
        Assert.Contains("14:35→15:10 (35分)", calcCandidates);

        // チルダ区切り 1435~1510 は時刻範囲が先頭に出る
        var tilde = new Keyboard();
        tilde.Type("1435~1510");
        tilde.Press(VirtualKeys.Convert);
        Assert.Equal("14:35〜15:10 (35分)", tilde.Host.View!.Candidates[0]);
    }

    [Fact]
    public static void DepartureAndArrivalReadings_OfferFormattedTimesOnlyForValidFourDigits()
    {
        var dep = new Keyboard();
        dep.Type("1435hatu ");
        Assert.Contains("14:35発", dep.Host.View!.Candidates);
        Assert.Contains("14時35分発", dep.Host.View.Candidates);

        var arr = new Keyboard();
        arr.Type("1510tyaku ");
        Assert.Contains("15:10着", arr.Host.View!.Candidates);
        Assert.Contains("15時10分着", arr.Host.View.Candidates);

        // 4 桁でない数字 (1はつ・100はつ) には反応しない
        var one = new Keyboard();
        one.Type("1hatu ");
        Assert.DoesNotContain(one.Host.View!.Candidates, c => c.Contains(':', StringComparison.Ordinal));
    }

    [Fact]
    public static void InvalidOrZeroLengthTimeRanges_DoNotTrigger()
    {
        foreach (var raw in new[] { "25:00-26:00", "14:99-15:00", "10:00-10:00", "100-200", "2400-0100" })
        {
            var k = new Keyboard();
            k.Type(raw);
            k.Press(VirtualKeys.Convert);
            var candidates = k.Host.View?.Candidates ?? [];
            Assert.DoesNotContain(candidates, c => c.Contains('〜', StringComparison.Ordinal) || c.Contains('→', StringComparison.Ordinal));
        }
    }
}
