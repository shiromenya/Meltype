// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

using Meltype.Config;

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

    // メール・URL・電話・郵便番号・ID 欄のラベルとして妥当な長さの上限 (長い説明文への誤爆を防ぐ)
    private const int MaxAlphanumericLabelLength = 32;

    private static readonly string[] AlphanumericExcludedTerms =
    [
        "本文", "件名", "タイトル", "題名", "名前", "氏名", "名称", "内容", "説明", "コメント",
        "メッセージ", "メモ", "備考", "住所", "検索", "サーチ", "フィルター", "フィルタ",
        "お問い合わせ", "質問", "感想", "ふりがな", "フリガナ", "カナ", "かな", "漢字", "日本語",
        "チャット", "chat", "search",
    ];

    private static readonly string[] AlphanumericFieldTerms =
    [
        "メールアドレス", "ﾒｰﾙｱﾄﾞﾚｽ", "e-mail", "email", "mail address",
        "webサイト", "ウェブサイト", "ホームページ",
        "郵便番号", "電話番号", "携帯番号", "fax番号", "telephone", "zip code", "postal code",
        "ユーザーid", "ユーザid", "ログインid", "会員id", "アカウントid", "user id", "login id", "username", "user name",
    ];

    // 短い ASCII 語は前後が ASCII 英字でないこと (単語境界) を要求し、hotel・tell・curly・iPhone 等への誤爆を防ぐ
    private static readonly string[] AlphanumericWordBoundaryTerms = ["url", "tel", "phone"];

    /// <summary>
    /// 入力欄のラベル (<see cref="ImeElement.Name"/>) がメールアドレス・URL・電話番号・郵便番号・ログイン ID などの
    /// 英数字で打つ入力欄か。該当するなら自動で英数 (直接入力) に切り替える。
    /// </summary>
    internal static bool IsAlphanumericField(ImeField? field)
    {
        if (field?.Element?.Name is not { Length: > 0 } raw) return false;
        if (IsPassword(field) || IsTerminal(field) ||
            field.Traits.Contains(ImeTrait.Email) || field.Traits.Contains(ImeTrait.Numeric) || field.Traits.Contains(ImeTrait.NonText))
            return false;

        var trimmed = raw.AsSpan().Trim();
        if (trimmed.IsEmpty || trimmed.Length > MaxAlphanumericLabelLength) return false;

        Span<char> buffer = stackalloc char[MaxAlphanumericLabelLength];
        var normalized = NormalizeLabel(trimmed, buffer);
        if (ContainsAny(normalized, AlphanumericExcludedTerms)) return false;
        return ContainsAny(normalized, AlphanumericFieldTerms) || ContainsWordBoundaryAny(normalized, AlphanumericWordBoundaryTerms);
    }

    private static ReadOnlySpan<char> NormalizeLabel(ReadOnlySpan<char> source, Span<char> destination)
    {
        for (var i = 0; i < source.Length; i++)
        {
            var c = source[i];
            if (c is >= 'Ａ' and <= 'Ｚ') c = (char)(c - 'Ａ' + 'a');
            else if (c is >= 'ａ' and <= 'ｚ') c = (char)(c - 'ａ' + 'a');
            else if (c is >= 'A' and <= 'Z') c = (char)(c - 'A' + 'a');
            else if (c is '－' or '‐' or '−') c = '-';
            else if (c == '　') c = ' ';
            destination[i] = c;
        }
        return destination[..source.Length];
    }

    private static bool ContainsAny(ReadOnlySpan<char> text, string[] terms)
    {
        foreach (var term in terms)
            if (text.Contains(term, StringComparison.Ordinal)) return true;
        return false;
    }

    private static bool ContainsWordBoundaryAny(ReadOnlySpan<char> text, string[] terms)
    {
        foreach (var term in terms)
        {
            var start = 0;
            while (start <= text.Length - term.Length)
            {
                var offset = text[start..].IndexOf(term, StringComparison.Ordinal);
                if (offset < 0) break;
                var index = start + offset;
                var end = index + term.Length;
                var leftOk = index == 0 || !char.IsAsciiLetter(text[index - 1]);
                var rightOk = end == text.Length || !char.IsAsciiLetter(text[end]);
                if (leftOk && rightOk) return true;
                start = index + 1;
            }
        }
        return false;
    }
}
