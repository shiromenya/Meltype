// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

using Meltype.Config;
using Meltype.Conversion;

namespace Meltype.Ime;

/// <summary>入力欄の性質 (パスワード欄・ターミナル・学習しない欄・ゲーム) と、入力を受け持つか。</summary>
internal static class ImeFields
{
    /// <summary>
    /// パスワード欄か。
    /// ワークアラウンド: ターミナルの sudo・ssh は、パスワードを尋ねていることを OS に知らせない (エコーを止めるだけ) ので、
    /// キャレットの前の行がパスワードのプロンプトならパスワード欄とする (#1201)。
    /// </summary>
    internal static bool IsPassword(ImeField? field) =>
        field is not null && (field.Traits.Contains(ImeTrait.Password) ||
            field.Before is { } before && IsTerminal(field) && LineContext.IsPasswordPrompt(before));

    /// <summary>
    /// ターミナルか。ImeTrait.Terminal は IBus・fcitx5・meltype-tty しか送らないので、Windows・macOS のためにアプリ・要素の名前でも見る。
    /// アプリ別設定の種類は見ない (種類を「一般」にしたターミナルでも、パスワードは日本語にしない)。
    /// </summary>
    internal static bool IsTerminal(ImeField field) =>
        field.Traits.Contains(ImeTrait.Terminal) || field.App is { } app && LineContext.ClassifyFocus(app, field.Element) == CodeFocus.Terminal;

    internal static bool ForbidsLearning(ImeField? field) => IsPassword(field) || field?.Traits.Contains(ImeTrait.Private) == true;

    /// <summary>
    /// この入力欄で入力を受け持つか。設定「動作モード」がこのフロントの入力方式で、一時停止中・アプリ別設定で OFF・ゲーム (Meltype キーボード)・パスワード欄・
    /// 日本語以外の入力言語 (設定)・メールアドレスと数字の入力欄・フロントが文字を送れない所・入力欄でない所 (アプリ別設定で「入力欄とみなす」アプリとターミナルを除く) でない。
    /// </summary>
    public static bool IsActive(IImeEnvironment environment, Settings settings, ImeField? field)
    {
        var traits = field?.Traits ?? [];
        var app = field?.App;
        return (environment.InputMethod is not { } method || settings.Mode == method) && settings.Enabled &&
            !IsPassword(field) && !traits.Contains(ImeTrait.Email) && !traits.Contains(ImeTrait.Numeric) && !traits.Contains(ImeTrait.Unreachable) &&
            !(settings.JapaneseKeyboardOnly && traits.Contains(ImeTrait.OtherLanguage)) &&
            !(traits.Contains(ImeTrait.NonText) && !IsGameChat(settings, field) && !settings.TreatsAsTextInput(app) && !(app is not null && LineContext.TerminalProcesses.Contains(app))) &&
            settings.IsAppEnabled(app) && !(environment.InputMethod == InputMode.Keyboard && IsGame(settings, field));
    }

    /// <summary>
    /// ゲームで、チャット欄が開いていないか。Meltype キーボードはゲームでは止める (チャット欄が開いている間 (IsGameChat) だけ受け持つ)。
    /// Meltype IME・macOS・Linux のフロントは OS の IME そのものなので、止めるとチャットで日本語を打てなくなる (#1805)。
    /// 受け持ったまま英数で始め、英数ではキーを横取りしない (自動判定もしない) ので、操作のキーはそのままゲームに届く。
    /// </summary>
    public static bool IsGame(Settings settings, ImeField? field) => IsGameApp(settings, field) && !IsGameChat(settings, field);

    /// <summary>
    /// ゲームで、チャット欄が開いている (ImeTrait.ImeContext)。Meltype IME・macOS・Linux のフロントは ImeContext を送らないので、false。
    /// 仕様と OS ごとの事実は docs/dev/TEXT_ENTRY.md。変更したら同じ PR で更新する。
    /// </summary>
    public static bool IsGameChat(Settings settings, ImeField? field) =>
        IsGameApp(settings, field) && field?.Traits.Contains(ImeTrait.ImeContext) == true;

    internal static bool IsGameApp(Settings settings, ImeField? field) =>
        settings.IsGame(field?.App, field?.Traits.Contains(ImeTrait.Game) == true);

    /// <summary>
    /// 入力欄に入ったことを、入力モードの表示で知らせるか。OS のシェルの画面 (GNOME のアプリ一覧の検索欄など) は、
    /// 開くアニメーションの途中のキャレットの位置しか知らせてこないので、入ったときは出さない。
    /// </summary>
    public static bool AnnouncesFocus(ImeEvent e) => e is ImeEvent.WithCaret { Caret.FocusEntered: true } && !ShellApps.Contains(e.Field?.App ?? "");

    internal static readonly HashSet<string> ShellApps = new(StringComparer.Ordinal) { "gnome-shell" };

    // ふりがな・フリガナ欄のラベルとして妥当な長さの上限 (長い説明文・自由記述欄への誤爆を防ぐ)
    private const int MaxFuriganaLabelLength = 24;

    private static readonly string[] FuriganaExcludedTerms =
    [
        "漢字", "検索", "サーチ", "コメント", "メッセージ", "備考", "住所", "メール", "パスワード",
        "url", "URL", "。", "ありません", "ません", "ではない", "不可", "禁止", "以外", "除く",
        "英数", "半角英", "アルファベット", "ローマ字", "NG", "について", "感想", "内容", "お問い合わせ", "本文", "理由", "テスト",
        "下の欄", "次の欄", "別欄",
    ];

    private static readonly string[] HalfWidthKatakanaHints = ["半角カタカナ", "半角カナ", "ﾊﾝｶｸｶﾀｶﾅ", "ﾊﾝｶｸｶﾅ"];

    private static readonly string[] FullWidthKatakanaHints =
    [
        "全角カタカナ", "全角カナ", "カタカナ", "ｶﾀｶﾅ", "(カナ)", "（カナ）", "[カナ]", "【カナ】",
    ];

    private static readonly string[] HiraganaHints =
    [
        "全角ひらがな", "全角かな", "ひらがな", "(かな)", "（かな）", "[かな]", "【かな】",
    ];

    private static readonly HashSet<string> ExactKatakanaLabels = new(StringComparer.Ordinal)
    {
        "セイ", "メイ", "カナ", "セイ・メイ", "セイ メイ", "セイ　メイ",
        "カナ氏名", "氏名カナ", "お名前カナ", "名前カナ", "カナ姓", "カナ名", "姓カナ", "名カナ",
    };

    private static readonly HashSet<string> ExactHiraganaLabels = new(StringComparer.Ordinal)
    {
        "せい", "めい", "かな", "せい・めい", "せい めい", "せい　めい",
        "かな氏名", "氏名かな", "お名前かな", "名前かな", "かな姓", "かな名", "姓かな", "名かな",
    };

    /// <summary>
    /// 入力欄のラベル (<see cref="ImeElement.Name"/>) がふりがな・フリガナ欄であれば、初期の変換モード
    /// (ひらがな・全角カタカナ・半角カタカナ) を返す。該当しなければ null。
    /// 「ふりがな（カタカナ）」「フリガナ（ひらがな）」のように見出しと文字種指定が混在するフォームでは、文字種指定を優先する。
    /// </summary>
    internal static DisplayMode? FuriganaMode(ImeField? field)
    {
        if (field?.Element?.Name is not { Length: > 0 } raw) return null;
        // ASCII だけの要素名 (エディターのファイル名や英語 UI 等) は、かな文字を含まないため割り当てなしで即座に抜ける
        if (!ContainsKanaChar(raw) || IsExcludedFuriganaField(field)) return null;

        var label = raw.AsSpan().Trim();
        if (label.IsEmpty || label.Length > MaxFuriganaLabelLength || ContainsAny(label, FuriganaExcludedTerms)) return null;

        // 1. 明示的な文字種指定を最優先 (例: ふりがな（カタカナ） → カタカナ、フリガナ（ひらがな） → ひらがな)
        if (ExplicitFuriganaMode(label) is { } explicitMode) return explicitMode;

        // 2. 必須マーク・記号を除いた見出し語で判定
        var normalized = NormalizeFuriganaLabel(label.ToString());
        if (normalized.Length == 0) return null;
        if (normalized.Contains("フリガナ", StringComparison.Ordinal) || normalized.Contains("ﾌﾘｶﾞﾅ", StringComparison.Ordinal) ||
            ExactKatakanaLabels.Contains(normalized))
            return DisplayMode.Katakana;
        if (normalized.Contains("ふりがな", StringComparison.Ordinal) || ExactHiraganaLabels.Contains(normalized))
            return DisplayMode.Hiragana;

        return null;
    }

    private static bool IsExcludedFuriganaField(ImeField field) =>
        IsPassword(field) || IsTerminal(field) ||
        field.Traits.Contains(ImeTrait.Email) || field.Traits.Contains(ImeTrait.Numeric) || field.Traits.Contains(ImeTrait.NonText);

    private static DisplayMode? ExplicitFuriganaMode(ReadOnlySpan<char> label)
    {
        if (ContainsAny(label, HalfWidthKatakanaHints)) return DisplayMode.HalfWidthKatakana;
        if (ContainsAny(label, FullWidthKatakanaHints)) return DisplayMode.Katakana;
        if (ContainsAny(label, HiraganaHints)) return DisplayMode.Hiragana;
        return null;
    }

    private static bool ContainsAny(ReadOnlySpan<char> text, string[] terms)
    {
        foreach (var term in terms)
            if (text.Contains(term, StringComparison.Ordinal)) return true;
        return false;
    }

    private static bool ContainsKanaChar(string text)
    {
        for (var i = 0; i < text.Length; i++)
        {
            var c = text[i];
            if (c is (>= '\u3041' and <= '\u30FF') or (>= '\uFF66' and <= '\uFF9F')) return true;
        }
        return false;
    }

    private static string NormalizeFuriganaLabel(string label)
    {
        var s = label
            .Replace("（必須）", "", StringComparison.Ordinal)
            .Replace("(必須)", "", StringComparison.Ordinal)
            .Replace("【必須】", "", StringComparison.Ordinal)
            .Replace("[必須]", "", StringComparison.Ordinal)
            .Replace("必須", "", StringComparison.Ordinal)
            .Replace("（任意）", "", StringComparison.Ordinal)
            .Replace("(任意)", "", StringComparison.Ordinal)
            .Replace("任意", "", StringComparison.Ordinal);
        return s.Trim(' ', '\t', '　', '*', '＊', '※', ':', '：', '(', ')', '（', '）', '[', ']', '【', '】');
    }
}
