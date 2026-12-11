// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

using Meltype.Composition;
using Meltype.Input;
using Meltype.Learning;
using static Meltype.DevTools.TypingHarness;

namespace Meltype.Tests;

/// <summary>入力欄の前後の文章にある英字識別子のゼロ学習予測補完 (<see cref="ContextIdentifiers"/>)。</summary>
public static class ContextIdentifierPredictionTests
{
    [Fact]
    public static void Predict_FindsPrefixAndAcronymMatchesOrderedByProximity()
    {
        var before = "まず UserAuthenticationService と fetch_order_history を確認し、次に UserAccessPolicy を見ます。";
        // 前方一致はキャレットに近い順（UserAccessPolicy が UserAuthenticationService より近い）
        Assert.Equal(["UserAccessPolicy", "UserAuthenticationService"], ContextIdentifiers.Predict("usera", before, null));

        // CamelCase / snake_case / kebab-case の語頭略語マッチ
        Assert.Equal(["UserAuthenticationService"], ContextIdentifiers.Predict("uas", before, null));
        Assert.Equal(["fetch_order_history"], ContextIdentifiers.Predict("foh", before, null));
        Assert.Equal(["wrap-selection-brackets"], ContextIdentifiers.Predict("wsb", null, "ブランチは wrap-selection-brackets です。"));

        // 完全一致は候補に出さない・数字のみや短い語は除外
        Assert.Empty(ContextIdentifiers.Predict("UserAccessPolicy", before, null));
        Assert.Empty(ContextIdentifiers.Predict("2026", "日付は 2026-12-11 です。", null));
    }

    [Fact]
    public static void Keyboard_OffersContextIdentifierInPredictionsAndCommitsWithoutLearning()
    {
        var phrases = new PhraseHistory(null);
        var k = new Keyboard(predictor: new Predictor(phrases, null, null));
        k.Host.PrecedingText = "障害の原因は UserAuthenticationService のタイムアウトです。\n修正対象の ";
        k.Type("usera");
        Assert.Contains("UserAuthenticationService", k.Host.View!.Predictions ?? []);

        // Tab で選んで Enter で確定できる
        k.Press(VirtualKeys.Tab);
        k.Press(VirtualKeys.Return);
        Assert.Equal("UserAuthenticationService", k.Host.Document);

        // 文脈が変わってその識別子が画面から消えたら、学習履歴に引きずられて残らない
        k.Host.PrecedingText = "";
        k.Type("usera");
        Assert.DoesNotContain("UserAuthenticationService", k.Host.View!.Predictions ?? []);

        // CamelCase 頭字語 (uas) もローマ字入力中から Tab 予測で補完できる
        var acronym = new Keyboard(predictor: new Predictor(new PhraseHistory(null), null, null));
        acronym.Host.PrecedingText = "UserAuthenticationService を呼び出す。";
        acronym.Type("uas");
        Assert.Contains("UserAuthenticationService", acronym.Host.View!.Predictions ?? []);

        // Private 入力欄では文脈識別子を予測に出さない
        var priv = new Keyboard(predictor: new Predictor(new PhraseHistory(null), null, null)) { Private = true };
        priv.Host.PrecedingText = "SecretInternalTokenName を参照";
        priv.Type("secreti");
        Assert.DoesNotContain("SecretInternalTokenName", priv.Host.View!.Predictions ?? []);
    }
}
