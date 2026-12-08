// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

using Meltype.Composition;
using Meltype.Dictionary;
using Meltype.Engine;
using Meltype.Learning;
using static Meltype.DevTools.TypingHarness;

namespace Meltype.Tests;

/// <summary>文章内の表記ゆれ統一・異体字の瞬間記憶 (<see cref="DocumentConsistency"/>)。</summary>
public static class DocumentConsistencyTests
{
    private sealed class VariantConverter(Dictionary<string, string[]> map) : TestConverter
    {
        public override IReadOnlyList<ConversionClause>? ConvertClauses(string hiragana, string? before) =>
            map.TryGetValue(hiragana, out var candidates)
                ? [new ConversionClause(hiragana, candidates[0]) { Candidates = candidates }]
                : null;
    }

    [Fact]
    public static void VariantKanji_InPrecedingText_IsPromotedToFirst()
    {
        var converter = new VariantConverter(new()
        {
            ["さいとう"] = ["斎藤", "斉藤", "齊藤", "齋藤"],
            ["よしのや"] = ["吉野家", "𠮷野家"],
        });
        var k = new Keyboard(converter: converter);
        k.Host.PrecedingText = "拝啓 齊藤様\nいつもお世話になっております。\n";
        k.Type("saitou ");
        Assert.Equal("齊藤", k.Showing);
        Assert.Equal("斎藤", k.Host.View!.Candidates![1]);

        // サロゲートペア異体字 (𠮷野家) も 2 文字以上として引き上がる
        var k2 = new Keyboard(converter: converter);
        k2.Host.PrecedingText = "昼食は𠮷野家に行った。\n";
        k2.Type("yosinoya ");
        Assert.Equal("𠮷野家", k2.Showing);
        Assert.Equal("吉野家", k2.Host.View!.Candidates![1]);
    }

    [Fact]
    public static void OkuriganaAndFollowingText_ArePromoted()
    {
        var converter = new VariantConverter(new()
        {
            ["おこなう"] = ["行う", "行なう"],
            ["さいとう"] = ["斎藤", "齊藤"],
        });
        var k = new Keyboard(converter: converter);
        k.Host.PrecedingText = "事前検証を行なう。\n次に本検証を";
        k.Type("okonau ");
        Assert.Equal("行なう", k.Showing);

        // キャレットの直後の文脈 (FollowingText) にも反応する
        var k2 = new Keyboard(converter: converter);
        k2.Host.FollowingText = "の件について、齊藤様に共有します。";
        k2.Type("saitou ");
        Assert.Equal("齊藤", k2.Showing);
    }

    [Fact]
    public static void KatakanaAndAsciiBoundary_PreventFalsePartialMatches()
    {
        // 「ユーザ」が「ユーザー」の中に部分一致しないこと
        Assert.Equal(-1, DocumentConsistency.FindBestDistance("ユーザー管理画面の", "", "ユーザ"));
        Assert.True(DocumentConsistency.FindBestDistance("ユーザ管理画面の", "", "ユーザ") >= 0);
        Assert.True(DocumentConsistency.FindBestDistance("ユーザー管理画面の", "", "ユーザー") >= 0);

        // 「Auth」が「AuthService」の中に部分一致しないこと
        Assert.Equal(-1, DocumentConsistency.FindBestDistance("AuthService is running", "", "Auth"));
        Assert.True(DocumentConsistency.FindBestDistance("Auth is running", "", "Auth") >= 0);

        // 変換時も「ユーザー」がある文章で「ユーザ」が第 1 候補のとき「ユーザー」を引き上げる
        var converter = new VariantConverter(new()
        {
            ["ゆーざー"] = ["ユーザ", "ユーザー"],
        });
        var k = new Keyboard(converter: converter);
        k.Host.PrecedingText = "ユーザー管理画面を確認する。\n";
        k.Type("yu-za- ");
        Assert.Equal("ユーザー", k.Showing);
    }

    [Fact]
    public static void TieBreaking_KeepsFirstIfMatched_OtherwisePrefersLongestThenClosest()
    {
        var converter = new VariantConverter(new()
        {
            ["さいとう"] = ["斎藤", "斉藤", "齊藤"],
        });

        // 第 1 候補「斎藤」がすでに文脈にある場合は並び替えない
        var k1 = new Keyboard(converter: converter);
        k1.Host.PrecedingText = "斎藤さんと齊藤さんが参加します。\n";
        k1.Type("saitou ");
        Assert.Equal("斎藤", k1.Showing);

        // 同じ長さの候補が複数あるときはキャレットに近い方を優先する
        var k2 = new Keyboard(converter: converter);
        k2.Host.PrecedingText = "斉藤さんのあとに齊藤さんが話した。\n";
        k2.Type("saitou ");
        Assert.Equal("齊藤", k2.Showing);

        // 長さが違う候補が複数あるときは長い方を優先する
        var converter2 = new VariantConverter(new()
        {
            ["ゆーざー"] = ["利用者", "ユーザ", "ユーザー"],
        });
        var k3 = new Keyboard(converter: converter2);
        k3.Host.PrecedingText = "ユーザー登録とユーザ管理\n";
        k3.Type("yu-za- ");
        Assert.Equal("ユーザー", k3.Showing);
    }

    [Fact]
    public static void IsEligible_ExcludesShortHiraganaHalfWidthAndEmoji()
    {
        Assert.False(DocumentConsistency.IsEligible("橋"));
        Assert.False(DocumentConsistency.IsEligible("箸を")); // 1 文字漢字 + 助詞
        Assert.False(DocumentConsistency.IsEligible("𠮷")); // サロゲートペア 1 文字
        Assert.False(DocumentConsistency.IsEligible("こと"));
        Assert.False(DocumentConsistency.IsEligible("する"));
        Assert.False(DocumentConsistency.IsEligible("ﾕｰｻﾞｰ"));
        Assert.False(DocumentConsistency.IsEligible("😊👍"));
        Assert.False(DocumentConsistency.IsEligible("1234"));

        Assert.True(DocumentConsistency.IsEligible("齊藤"));
        Assert.True(DocumentConsistency.IsEligible("行なう"));
        Assert.True(DocumentConsistency.IsEligible("ユーザー"));
        Assert.True(DocumentConsistency.IsEligible("𠮷野家"));
    }

    [Fact]
    public static void RespectsLearnedHistoryAndUserDictionary_AndDoesNotPolluteLearning()
    {
        var converter = new VariantConverter(new()
        {
            ["さいとう"] = ["斎藤", "齊藤"],
        });

        // 変換履歴で明示的に学習済みの候補は上書きしない
        var history = new ConversionHistory(null);
        history.Remember("さいとう", "斎藤");
        var k1 = new Keyboard(converter: converter, history: history);
        k1.Host.PrecedingText = "齊藤様\n";
        k1.Type("saitou ");
        Assert.Equal("斎藤", k1.Showing);

        // ユーザー辞書に登録された候補は上書きしない
        var userDict = new UserDictionary(null);
        userDict.Add("さいとう", "斎藤");
        var k2 = new Keyboard(converter: converter, userDictionary: userDict);
        k2.Host.PrecedingText = "齊藤様\n";
        k2.Type("saitou ");
        Assert.Equal("斎藤", k2.Showing);

        // 文脈一致で引き上がった候補をそのまま Enter で確定しても、変換履歴には記録しない（他文書を汚染しない）
        var cleanHistory = new ConversionHistory(null);
        var k3 = new Keyboard(converter: converter, history: cleanHistory);
        k3.Host.PrecedingText = "齊藤様\n";
        k3.Type("saitou \n");
        Assert.Equal("齊藤", k3.Host.Document);
        Assert.Null(cleanHistory.Get("さいとう"));
    }

    [Fact]
    public static void LiveConversion_PromotesContextConsistentCandidate()
    {
        var converter = new VariantConverter(new()
        {
            ["さいとう"] = ["斎藤", "齊藤"],
        });
        var k = new Keyboard(live: true, converter: converter);
        k.Host.PrecedingText = "拝啓 齊藤様\n";
        k.Type("saitou");
        Assert.Equal("齊藤", k.Showing);
    }
}
