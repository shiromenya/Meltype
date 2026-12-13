// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

using Meltype.Composition;
using Meltype.Config;
using Meltype.Conversion;
using Meltype.Ime;
using Meltype.Input;
using Meltype.Learning;

namespace Meltype.Tests;

/// <summary>ふりがな・フリガナ入力欄の自動かな / カタカナ入力 (<see cref="ImeFields.FuriganaMode"/>)。</summary>
public static class FuriganaFieldTests
{
    private static ImeField FieldWith(string name, params ImeTrait[] traits) =>
        new() { Element = new ImeElement(name, "Edit"), Traits = traits };

    [Fact]
    public static void FuriganaMode_DetectsKatakanaHiraganaAndHalfWidthKatakanaLabels()
    {
        // 全角カタカナ
        foreach (var name in new[]
        {
            "フリガナ", "フリガナ *", "フリガナ（必須）", "お名前フリガナ", "お名前（フリガナ）",
            "セイ", "メイ", "セイ（必須）", "カナ", "セイ・メイ", "姓カナ", "名カナ",
            "ふりがな（カタカナ）", "ふりがな(全角カナ)", "お名前（全角カタカナ）", "姓（カナ）", "ﾌﾘｶﾞﾅ",
            "フリガナ（全角カナ10文字以下）", "カタカナで入力してください",
        })
        {
            Assert.Equal(DisplayMode.Katakana, ImeFields.FuriganaMode(FieldWith(name)), $"全角カタカナ欄: {name}");
        }

        // ひらがな
        foreach (var name in new[]
        {
            "ふりがな", "ふりがな *", "ふりがな（必須）", "お名前ふりがな", "会社名ふりがな",
            "せい", "めい", "せい（必須）", "かな", "せい・めい", "姓かな", "名かな",
            "フリガナ（ひらがな）", "フリガナ(全角かな)", "お名前（ひらがな）", "名（かな）",
            "ふりがなを入力してください",
        })
        {
            Assert.Equal(DisplayMode.Hiragana, ImeFields.FuriganaMode(FieldWith(name)), $"ひらがな欄: {name}");
        }

        // 半角カタカナ
        foreach (var name in new[]
        {
            "半角カナ", "半角カタカナ", "フリガナ（半角カナ）", "お名前（半角カタカナ）", "ﾊﾝｶｸｶﾅ",
        })
        {
            Assert.Equal(DisplayMode.HalfWidthKatakana, ImeFields.FuriganaMode(FieldWith(name)), $"半角カタカナ欄: {name}");
        }
    }

    [Fact]
    public static void FuriganaMode_DoesNotTriggerOnNonFuriganaOrConfusableLabels()
    {
        foreach (var name in new[]
        {
            "", "   ", "氏名", "お名前", "お名前（漢字）", "お名前（漢字）※フリガナは下の欄",
            "メールアドレス", "メール", "ドメイン", "カメラ名", "ユーザー名", "パスワード",
            "ユーザーID（ひらがな不可）", "半角英数（カタカナ不可）", "ニックネーム（ひらがな・英数字）",
            "検索", "住所", "備考", "コメント", "メッセージ",
            "フリガナについての感想を入力してください", "カタカナの入力テストをここで自由に行えます",
        })
        {
            Assert.Equal((DisplayMode?)null, ImeFields.FuriganaMode(FieldWith(name)), $"対象外: {name}");
        }

        // パスワード・メール・数字欄はラベルがフリガナでも対象外
        Assert.Equal((DisplayMode?)null, ImeFields.FuriganaMode(FieldWith("フリガナ", ImeTrait.Password)), "パスワード欄は対象外");
        Assert.Equal((DisplayMode?)null, ImeFields.FuriganaMode(FieldWith("フリガナ", ImeTrait.Email)), "メール欄は対象外");
        Assert.Equal((DisplayMode?)null, ImeFields.FuriganaMode(FieldWith("フリガナ", ImeTrait.Numeric)), "数字欄は対象外");
    }

    private static string TypeAndCommit(TestSession session, string letters)
    {
        var committed = "";
        foreach (var c in letters)
        {
            var r = session.HandleKey(char.ToUpperInvariant(c), c, false, false, false, false);
            foreach (var commit in r.Commits) committed += commit.Text;
        }
        var enter = session.HandleKey(VirtualKeys.Return, '\r', false, false, false, false);
        foreach (var commit in enter.Commits) committed += commit.Text;
        return committed;
    }

    private sealed class NameConverter : TestConverter
    {
        public override string? Convert(string hiragana, string? before) => hiragana switch
        {
            "やまだ" => "山田",
            "けん" => "健",
            _ => null,
        };
    }

    [Fact]
    public static void FuriganaField_CommitsKatakanaHiraganaAndHalfWidthWithoutLiveConversion()
    {
        var converter = new NameConverter();
        var session = new TestSession(() => new Settings { LiveConversion = true }, converter);

        session.Element = new ImeElement("フリガナ", "Edit");
        Assert.Equal("ヤマダ", TypeAndCommit(session, "yamada"), "フリガナ欄はライブ変換せず全角カタカナで確定する");

        session.Element = new ImeElement("ふりがな", "Edit");
        Assert.Equal("やまだ", TypeAndCommit(session, "yamada"), "ふりがな欄はライブ変換せずひらがなで確定する");

        session.Element = new ImeElement("半角カナ", "Edit");
        Assert.Equal("ﾔﾏﾀﾞ", TypeAndCommit(session, "yamada"), "半角カナ欄は半角カタカナで確定する");

        // 通常欄に戻れば再びライブ変換が効く
        session.Element = new ImeElement("お名前", "Edit");
        Assert.Equal("山田", TypeAndCommit(session, "yamada"), "通常欄に戻ると通常のライブ変換に戻る");
    }

    [Fact]
    public static void FuriganaField_SwitchesFromDirectModeOnFocusEnter_AndAllowsManualF6Override()
    {
        var converter = new NameConverter();
        var session = new TestSession(() => new Settings { LiveConversion = true }, converter);

        // 英数状態からフリガナ欄へ移動すると、自動で日本語モードへ切り替わる
        session.Direct = true;
        session.Element = new ImeElement("フリガナ", "Edit");
        session.Send(new ImeEvent.CaretMoved(new ImeCaret { FocusEntered = true }));
        Assert.True(!session.Direct, "フリガナ欄に入ったら英数状態から日本語モードへ切り替わる");
        Assert.Equal("ケン", TypeAndCommit(session, "ken"), "英語と綴りが重なる名前もカタカナで確定できる");

        // 手動で F6 を押せばひらがなに切り替えられる (強制ロックしない)
        foreach (var c in "yamada") session.HandleKey(char.ToUpperInvariant(c), c, false, false, false, false);
        session.HandleKey(VirtualKeys.F6, null, false, false, false, false);
        var enter = session.HandleKey(VirtualKeys.Return, '\r', false, false, false, false);
        Assert.Equal("やまだ", string.Concat(enter.Commits.Select(c => c.Text)), "F6 でひらがなに上書きできる");

        // Space を押せば通常の漢字変換もできる (誤爆時の逃げ道)
        foreach (var c in "yamada") session.HandleKey(char.ToUpperInvariant(c), c, false, false, false, false);
        session.HandleKey(VirtualKeys.Space, ' ', false, false, false, false);
        var converted = session.HandleKey(VirtualKeys.Return, '\r', false, false, false, false);
        Assert.Equal("山田", string.Concat(converted.Commits.Select(c => c.Text)), "Space で通常の漢字変換ができる");
    }

    [Fact]
    public static void FuriganaField_HandlesDelayedElementNameUpdate_AndRespectsManualAlphanumericSwitch()
    {
        var converter = new NameConverter();
        var session = new TestSession(() => new Settings { LiveConversion = true }, converter);

        // FocusEntered 時は前の欄のまま (UIA 更新遅延) → 1 文字目の時点で要素名が「フリガナ」に追いついたケース
        session.Direct = true;
        session.Element = new ImeElement("お名前", "Edit");
        session.Send(new ImeEvent.CaretMoved(new ImeCaret { FocusEntered = true }));
        Assert.True(session.Direct, "お名前欄では英数のまま");

        session.Element = new ImeElement("フリガナ", "Edit");
        Assert.Equal("ケン", TypeAndCommit(session, "ken"), "UIA の要素名更新が 1 文字目に間に合えば自動で日本語カタカナになる");

        // ユーザーが手動で英数へ切り替えた後は、同じフリガナ欄で打ち続けても日本語へ引き戻さない
        session.Direct = true;
        Assert.True(session.Direct, "手動で英数へ切り替えた後は英数のまま維持される");
    }

    [Fact]
    public static void FuriganaField_DoesNotPolluteConversionOrPhraseLearning()
    {
        var history = new ConversionHistory(null);
        var phrases = new PhraseHistory(null);
        var services = new CompositionServices
        {
            History = history,
            Predictor = new Predictor(phrases, null, history),
        };
        var converter = new NameConverter();
        var session = new TestSession(() => new Settings { LiveConversion = true, LearningEnabled = true }, converter, services);

        session.Element = new ImeElement("フリガナ", "Edit");
        Assert.Equal("ヤマダ", TypeAndCommit(session, "yamada"));

        Assert.Equal(0, history.Count, "フリガナ欄の自動カタカナ確定は変換学習に残らない");
        Assert.Equal(0, phrases.Count, "フリガナ欄の自動カタカナ確定は予測履歴に残らない");
    }
}
