// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

using Meltype.Config;
using Meltype.Ime;
using static Meltype.DevTools.TypingHarness;

namespace Meltype.Tests;

/// <summary>一般入力欄での Markdown フェンスコードブロック（``` / ~~~）自動認識のテスト。</summary>
public static class MarkdownCodeBlockTests
{
    [Fact]
    public static void FencedCodeBlockKind_DetectsCodeCommentsStringsAndClose()
    {
        var settings = new Settings();

        // コードブロック外・インラインコード・2 連バッククォートは null
        Assert.Null(LineContext.FencedCodeBlockKind("ふつうの文章です", settings));
        Assert.Null(LineContext.FencedCodeBlockKind("ここは ``inline`` です\n", settings));
        Assert.Null(LineContext.FencedCodeBlockKind("```inline``` です\n", settings));

        // 開始フェンス行で言語名を打っている間も Code 扱い
        Assert.Equal(LineKind.Code, LineContext.FencedCodeBlockKind("説明:\n```", settings));
        Assert.Equal(LineKind.Code, LineContext.FencedCodeBlockKind("説明:\n```py", settings));

        // コードブロック内のコード行・コメント行・文字列リテラル
        Assert.Equal(LineKind.Code, LineContext.FencedCodeBlockKind("```python\ndef hello():\n    ", settings));
        Assert.Equal(LineKind.Comment, LineContext.FencedCodeBlockKind("```python\n# ", settings));
        Assert.Equal(LineKind.Comment, LineContext.FencedCodeBlockKind("```csharp\n// ", settings));
        Assert.Equal(LineKind.String, LineContext.FencedCodeBlockKind("```csharp\nvar s = \"", settings));

        // ブロックより前の文章に未閉じ引用符があってもコードブロック内には漏れない
        Assert.Equal(LineKind.Code, LineContext.FencedCodeBlockKind("前の文章 \"未閉じ\n```\nvar x = ", settings));

        // 閉じフェンスの次の行からは通常の文章に戻る
        Assert.Null(LineContext.FencedCodeBlockKind("```python\nprint(1)\n```\n", settings));

        // ~~~ フェンスや 4 連フェンス（内側の 3 連では閉じない）にも対応
        Assert.Equal(LineKind.Code, LineContext.FencedCodeBlockKind("~~~js\nconst a = 1;\n", settings));
        Assert.Null(LineContext.FencedCodeBlockKind("~~~js\nconst a = 1;\n~~~\n", settings));
        Assert.Equal(LineKind.Code, LineContext.FencedCodeBlockKind("````md\n```\n", settings));
        Assert.Null(LineContext.FencedCodeBlockKind("````md\n```\n````\n", settings));
    }

    [Fact]
    public static void GeneralField_AutoSwitchesToCodeInsideFencedBlockAndReturnsAfterClose()
    {
        // 一般入力欄 (Code = false) でも ``` 内は英数パススルー、コメントは日本語、``` で閉じると日本語に戻る
        var k = new Keyboard();
        k.Host.PrecedingText = "サンプル:\n```python\n";
        k.Type("nihongo = 1\n");
        Assert.Equal("nihongo = 1\n", k.Host.Document);

        var comment = new Keyboard();
        comment.Host.PrecedingText = "```python\n# ";
        comment.Type("nihongo\n");
        Assert.Equal("にほんご", comment.Host.Document);

        var afterClose = new Keyboard();
        afterClose.Host.PrecedingText = "```python\nprint(1)\n```\n";
        afterClose.Type("nihongo\n");
        Assert.Equal("にほんご", afterClose.Host.Document);
    }
}
