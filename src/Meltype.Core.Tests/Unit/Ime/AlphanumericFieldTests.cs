// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

using Meltype.Config;
using Meltype.Ime;

namespace Meltype.Tests;

/// <summary>メールアドレス・URL・電話番号・郵便番号・ログイン ID 欄の自動英数切替と通常欄への自動復帰。</summary>
public static class AlphanumericFieldTests
{
    private static ImeField Field(string name, string app = "msedge.exe", string className = "Edit") =>
        new() { App = app, Element = new(name, className) };

    private static TestSession NewSession() => new(() => new Settings()) { AppName = "msedge.exe" };

    [Theory]
    [InlineData("メールアドレス")]
    [InlineData("メールアドレス（必須）")]
    [InlineData("メールアドレス（確認用）")]
    [InlineData("E-mail")]
    [InlineData("Email")]
    [InlineData("Ｅ−ｍａｉｌ")]
    [InlineData("URL")]
    [InlineData("ＵＲＬ")]
    [InlineData("Webサイト")]
    [InlineData("ホームページ")]
    [InlineData("郵便番号")]
    [InlineData("電話番号")]
    [InlineData("携帯番号")]
    [InlineData("FAX番号")]
    [InlineData("TEL")]
    [InlineData("ご自宅TEL")]
    [InlineData("Phone number")]
    [InlineData("Telephone")]
    [InlineData("Zip code")]
    [InlineData("ユーザーID")]
    [InlineData("ユーザーＩＤ")]
    [InlineData("ログインID")]
    [InlineData("username")]
    public static void IsAlphanumericField_MatchesTargetLabels(string label)
    {
        Assert.True(ImeFields.IsAlphanumericField(Field(label)), label);
    }

    [Theory]
    [InlineData("メールの件名")]
    [InlineData("メール本文")]
    [InlineData("メールアドレスを検索")]
    [InlineData("サイトのタイトル")]
    [InlineData("URLの説明")]
    [InlineData("電話番号の備考")]
    [InlineData("ユーザー名")]
    [InlineData("お名前")]
    [InlineData("ご住所")]
    [InlineData("お問い合わせ内容")]
    [InlineData("フリガナ")]
    [InlineData("ふりがな")]
    [InlineData("Hotel")]
    [InlineData("Tell us more")]
    [InlineData("Curly braces")]
    [InlineData("iPhone")]
    [InlineData("smartphone")]
    [InlineData("microphone")]
    [InlineData("メールアドレスを入力してください（半角英数字32文字以内で入力してください）")]
    public static void IsAlphanumericField_ExcludesNonAlphanumericLabels(string label)
    {
        Assert.False(ImeFields.IsAlphanumericField(Field(label)), label);
    }

    [Fact]
    public static void FocusIntoEmailAndBackToNormal_SwitchesToAlphanumericAndRestoresJapanese()
    {
        var session = NewSession();
        // セッション開始済み (日本語モード) からメールアドレス欄へ
        session.Direct = false;
        session.Element = new("メールアドレス", "EmailBox");
        session.Send(new ImeEvent.CaretMoved(new ImeCaret { Moved = true, FocusEntered = true }));
        Assert.Equal(ImeLanguageMode.Alphanumeric, session.State.LanguageMode);

        // 次の通常欄 (ご住所) へ移ると自動で日本語へ復帰
        session.Element = new("ご住所", "AddressBox");
        session.Send(new ImeEvent.CaretMoved(new ImeCaret { Moved = true, FocusEntered = true }));
        Assert.Equal(ImeLanguageMode.Japanese, session.State.LanguageMode);
    }

    [Fact]
    public static void InitialFocusIntoEmailBeforeAnyKey_StartsInAlphanumericAndRestoresJapanese()
    {
        var session = NewSession();
        session.Element = new("メールアドレス", "EmailBox");
        session.Send(new ImeEvent.CaretMoved(new ImeCaret { Moved = true, FocusEntered = true }));
        Assert.Equal(ImeLanguageMode.Alphanumeric, session.State.LanguageMode);

        // 起動直後の初回フォーカスからでも、次の通常欄へ移れば自動で日本語へ戻る
        session.Element = new("ご住所", "AddressBox");
        session.Send(new ImeEvent.CaretMoved(new ImeCaret { Moved = true, FocusEntered = true }));
        Assert.Equal(ImeLanguageMode.Japanese, session.State.LanguageMode);
    }

    [Fact]
    public static void AlphanumericField_OverridesSharedClassLearnedJapaneseMode()
    {
        var session = NewSession();
        // ブラウザで同じクラス名 ("") に日本語モードが学習されている状態を作る
        session.Element = new("お名前", "");
        session.Direct = true;
        session.Send(new ImeEvent.CaretMoved(new ImeCaret { Moved = true, FocusEntered = true }));
        session.Direct = false; // FreshFocus 中の手動切替で msedge.exe\t => true を学習

        // 同じクラス名でも、明確なメールアドレス欄なら自動英数が優先される
        session.Element = new("メールアドレス", "");
        session.Send(new ImeEvent.CaretMoved(new ImeCaret { Moved = true, FocusEntered = true }));
        Assert.Equal(ImeLanguageMode.Alphanumeric, session.State.LanguageMode);
    }

    [Fact]
    public static void StartedInAlphanumeric_DoesNotAutoSwitchToJapaneseOnNextField()
    {
        var session = NewSession();
        // 最初から英数モードにしておく
        session.Element = new("お名前", "NameBox");
        session.Direct = true;
        Assert.Equal(ImeLanguageMode.Alphanumeric, session.State.LanguageMode);

        session.Element = new("メールアドレス", "EmailBox");
        session.Send(new ImeEvent.CaretMoved(new ImeCaret { Moved = true, FocusEntered = true }));
        session.Element = new("ご住所", "AddressBox");
        session.Send(new ImeEvent.CaretMoved(new ImeCaret { Moved = true, FocusEntered = true }));
        Assert.Equal(ImeLanguageMode.Alphanumeric, session.State.LanguageMode);
    }

    [Fact]
    public static void ManualSwitchToJapaneseInEmailField_IsRespectedAndCancelsAutoRestore()
    {
        var session = NewSession();
        session.Element = new("メールアドレス", "EmailBox");
        session.Send(new ImeEvent.CaretMoved(new ImeCaret { Moved = true, FocusEntered = true }));
        Assert.Equal(ImeLanguageMode.Alphanumeric, session.State.LanguageMode);

        // 利用者が手動で日本語へ切り替え
        session.Direct = false;
        Assert.Equal(ImeLanguageMode.Japanese, session.State.LanguageMode);

        // さらに手動で英数にしたあと通常欄へ移っても、自動復帰はキャンセルされている
        session.Direct = true;
        session.Element = new("ご住所", "AddressBox");
        session.Send(new ImeEvent.CaretMoved(new ImeCaret { Moved = true, FocusEntered = true }));
        Assert.Equal(ImeLanguageMode.Alphanumeric, session.State.LanguageMode);
    }

    [Fact]
    public static void DelayedElementNameArrival_StillSwitchesAndRestores()
    {
        var session = NewSession();
        session.Direct = false;
        // フォーカス直後はまだ要素名が届いていない
        session.Element = null;
        session.Send(new ImeEvent.CaretMoved(new ImeCaret { Moved = true, FocusEntered = true }));
        Assert.Equal(ImeLanguageMode.Japanese, session.State.LanguageMode);

        // 次のイベントで要素名が届いた瞬間に英数へ切り替わる
        session.Element = new("電話番号", "TelBox");
        session.Send(new ImeEvent.StateRequested());
        Assert.Equal(ImeLanguageMode.Alphanumeric, session.State.LanguageMode);

        // 要素名が通常欄へ変わったら日本語へ戻る
        session.Element = new("備考", "NoteBox");
        session.Send(new ImeEvent.StateRequested());
        Assert.Equal(ImeLanguageMode.Japanese, session.State.LanguageMode);
    }
}
