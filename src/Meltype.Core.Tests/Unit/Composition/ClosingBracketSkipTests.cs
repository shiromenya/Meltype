// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

using System.Text.Json;
using Meltype.Composition;
using Meltype.Config;
using Meltype.Conversion;
using Meltype.Input;

namespace Meltype.Tests;

/// <summary>設定「カッコを打ったら中にカーソルを移動」ON 時の、閉じ括弧の自動スキップ (Type-over)。</summary>
public static class ClosingBracketSkipTests
{
    private static TypingHarness.Keyboard NewKeyboard(bool cursorIntoBrackets = true, string? after = null)
    {
        var keyboard = new TypingHarness.Keyboard { CursorIntoBrackets = cursorIntoBrackets };
        keyboard.Host.FollowingText = after;
        return keyboard;
    }

    [Theory]
    [InlineData(']', "」")]
    [InlineData(']', "』")]
    [InlineData(']', "】")]
    [InlineData(']', "]")]
    [InlineData(')', "）")]
    [InlineData(')', ")")]
    [InlineData('}', "｝")]
    [InlineData('}', "}")]
    [InlineData('>', "》")]
    [InlineData('>', ">")]
    public static void Idle_SkipsMatchingClosingBracket(char closingKey, string after)
    {
        var k = NewKeyboard(cursorIntoBrackets: true, after: after);
        k.Type(closingKey.ToString());
        Assert.Equal("", k.Host.Document);
        Assert.Null(k.Host.View);
        Assert.Contains("down:27", k.Host.Events);
    }

    [Fact]
    public static void Typing_CommitsTextAndSkipsClosingBracket()
    {
        var k = NewKeyboard(cursorIntoBrackets: true, after: "」");
        k.Type("tesuto]");
        Assert.Equal("てすと", k.Host.Document);
        Assert.Null(k.Host.View);
        Assert.Contains("down:27", k.Host.Events);
    }

    [Fact]
    public static void Typing_SettlesTrailingNBeforeSkipping()
    {
        var k = NewKeyboard(cursorIntoBrackets: true, after: "」");
        k.Type("hon]");
        Assert.Equal("ほん", k.Host.Document);
        Assert.Null(k.Host.View);
        Assert.Contains("down:27", k.Host.Events);
    }

    [Fact]
    public static void Converting_CommitsSelectedCandidateAndSkipsClosingBracket()
    {
        var k = NewKeyboard(cursorIntoBrackets: true, after: "）");
        k.Type("ai");
        k.Press(VirtualKeys.Space);
        k.Type(")");
        Assert.True(k.Host.Document.Length > 0);
        Assert.Null(k.Host.View);
        Assert.Contains("down:27", k.Host.Events);
    }

    [Fact]
    public static void NestedUnclosedOpener_DoesNotSkipOuterClosingBracket()
    {
        // 外側に ） があっても、未確定入力内に未閉じの ( があるときは内側の閉じ括弧として入力する
        var k = NewKeyboard(cursorIntoBrackets: true, after: "）");
        k.Type("(ai)");
        Assert.DoesNotContain("down:27", k.Host.Events);
        k.Press(VirtualKeys.Return);
        Assert.Equal("(あい)", k.Host.Document);
    }

    [Fact]
    public static void DisabledSetting_TypesClosingBracketNormally()
    {
        var k = NewKeyboard(cursorIntoBrackets: false, after: "」");
        k.Type("]");
        Assert.DoesNotContain("down:27", k.Host.Events);
        k.Press(VirtualKeys.Return);
        Assert.Equal("」", k.Host.Document);
    }

    [Fact]
    public static void MismatchedBracketKind_DoesNotSkip()
    {
        var k = NewKeyboard(cursorIntoBrackets: true, after: "」");
        k.Type(")");
        Assert.DoesNotContain("down:27", k.Host.Events);
        k.Press(VirtualKeys.Return);
        Assert.Equal(")", k.Host.Document);
    }

    [Fact]
    public static void SelectionPresent_DoesNotSkip()
    {
        var k = NewKeyboard(cursorIntoBrackets: true, after: "」");
        k.Host.Selection = new ReconversionSelection("foo", "foo");
        k.Type("]");
        Assert.DoesNotContain("down:27", k.Host.Events);
        Assert.NotNull(k.Host.View);
    }

    [Fact]
    public static void DirectMode_PassesThroughWithoutSkipping()
    {
        var k = NewKeyboard(cursorIntoBrackets: true, after: ")");
        k.Press(VirtualKeys.OemAttn); // 英数モードへ
        k.Type(")");
        Assert.DoesNotContain("down:27", k.Host.Events);
        Assert.Equal(")", k.Host.Document);
    }

    [Fact]
    public static void JsonProtocol_SerializesMoveCaretForward()
    {
        var result = new SessionResult(true, [new TextEdit(0, "テスト", CaretForward: 1)], null);
        using var doc = JsonDocument.Parse(result.ToJson());
        var commit = doc.RootElement.GetProperty("commits")[0];
        Assert.Equal("テスト", commit.GetProperty("text").GetString());
        Assert.Equal(0, commit.GetProperty("moveCaretBack").GetInt32());
        Assert.Equal(1, commit.GetProperty("moveCaretForward").GetInt32());
    }
}
