// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

using Meltype.Input;

namespace Meltype.Tests;

/// <summary>すでに書かれた URL・パス・メールアドレスの途中や末尾へ追記するときの保護継続。</summary>
public static class ProtectedPrefixContinuationTests
{
    private static TypingHarness.Keyboard KeyboardAt(string before, string? after = null)
    {
        var keyboard = new TypingHarness.Keyboard();
        keyboard.Host.PrecedingText = before;
        keyboard.Host.FollowingText = after;
        return keyboard;
    }

    [Theory]
    [InlineData("https://example.com/", null, "yamada", "yamada")]
    [InlineData("詳細は https://example.com/path?", null, "name=taro", "name=taro")]
    [InlineData("https://example.com", null, "/yamada", "/yamada")]
    [InlineData("https://example.com/search", null, "?q=nihongo", "?q=nihongo")]
    [InlineData("https://ex", "ample.com", "tra", "tra")]
    [InlineData(@"C:\Users\", null, "yamada", "yamada")]
    [InlineData(@"C:\Users", null, @"\yamada", @"\yamada")]
    [InlineData("~/local/", null, "yamada", "yamada")]
    [InlineData("../src/", null, "yamada", "yamada")]
    [InlineData("./", null, "kuraido", "kuraido")]
    [InlineData("yamada@example.", null, "com", "com")]
    [InlineData("yamada@", null, "nihongo", "nihongo")]
    public static void ContinuingProtectedToken_StaysRawAscii(string before, string? after, string typed, string expected)
    {
        var k = KeyboardAt(before, after);
        k.Type(typed);
        k.Press(VirtualKeys.Return);
        Assert.Equal(expected, k.Host.Document);
    }

    [Theory]
    [InlineData("https://example.com", null, "womiru", "をみる")]
    [InlineData("https://example.com", null, ".kyouha", ".きょうは")]
    [InlineData("A/", null, "yamada", "やまだ")]
    [InlineData("Hello.", null, "yamada", "やまだ")]
    public static void NonContinuationContext_ConvertsAsJapaneseNormally(string before, string? after, string typed, string expected)
    {
        var k = KeyboardAt(before, after);
        k.Type(typed);
        k.Press(VirtualKeys.Return);
        Assert.Equal(expected, k.Host.Document);
    }

    [Fact]
    public static void ContinuingProtectedToken_CanStillBeForcedToHiraganaWithF6()
    {
        var k = KeyboardAt("https://example.com/");
        k.Type("yamada");
        k.Press(VirtualKeys.F6);
        k.Press(VirtualKeys.Return);
        Assert.Equal("やまだ", k.Host.Document);
    }
}
