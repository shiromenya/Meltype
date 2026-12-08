// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

using System.Globalization;
using System.Text;
using Meltype.Libraries.Chars;

namespace Meltype.Composition;

/// <summary>
/// 入力欄の前後にある文章（直前・直後の文脈）にすでに現れている表記と同じ候補を、
/// 変換候補の先頭に引き上げる（表記ゆれ統一・異体字の瞬間記憶）。
/// 設定や学習履歴には書き込まず、その文書の文脈内だけで一時的に働く。
/// </summary>
internal static class DocumentConsistency
{
    /// <summary>前後の文脈を走査する最大文字数（キャレット近傍のみを対象にし、長文でも O(1) に抑える）。</summary>
    private const int MaxWindowChars = 2000;

    /// <summary>
    /// 日本語の文節の並びに対し、前後の文脈（<paramref name="before"/> および <see cref="CompositionEnv.Context"/> の直後の文脈）に
    /// すでに現れている候補があれば先頭に引き上げる。
    /// 変換エンジンの答えがすでに文脈に一致している場合や、文脈ルール・変換履歴・ユーザー辞書で明示的に選ばれた候補は動かさない。
    /// </summary>
    internal static List<Clause> PreferFromContext(CompositionEnv env, List<Clause> clauses, string before)
    {
        if (clauses.Count == 0) return clauses;
        var after = env.Context().FollowingText ?? "";
        var beforeSpan = before.Length > MaxWindowChars ? before.AsSpan(before.Length - MaxWindowChars) : before.AsSpan();
        var afterSpan = after.Length > MaxWindowChars ? after.AsSpan(0, MaxWindowChars) : after.AsSpan();
        if (beforeSpan.IsEmpty && afterSpan.IsEmpty) return clauses;

        for (var i = 0; i < clauses.Count; i++)
        {
            if (clauses[i] is Clause.Japanese japanese && PreferForClause(env, japanese, beforeSpan, afterSpan) is { } preferred)
            {
                clauses[i] = ClauseCandidates.Prefer(japanese, preferred);
            }
        }
        return clauses;
    }

    private static string? PreferForClause(CompositionEnv env, Clause.Japanese clause, ReadOnlySpan<char> before, ReadOnlySpan<char> after)
    {
        var first = clause.First;
        // AnswerFixes（文脈の手がかり・変換履歴・助詞・記号・感嘆詞など）が変換エンジンの答えを上書き済みの場合は尊重する。
        if (clause.Engine is { } engine && first != engine) return null;
        if (env.Learning.LearnedConversion(clause.Reading) == first) return null;
        if (env.Services.UserDictionary?.Lookup(clause.Reading).Contains(first) == true) return null;

        // 現在の第 1 候補がすでに文脈に現れていれば並び替えない。
        if (first.Length >= 2 && FindBestDistance(before, after, first) >= 0) return null;

        string? best = null;
        var bestDistance = int.MaxValue;

        for (var i = 1; i < clause.Built.Count; i++) Consider(before, after, first, clause.Built[i], ref best, ref bestDistance);

        if (clause.EngineCandidates is { } engineCandidates)
        {
            foreach (var candidate in engineCandidates)
            {
                Consider(before, after, first, TextChars.NormalizeHalfWidth(candidate, clause.Reading), ref best, ref bestDistance);
            }
        }

        if (env.Services.Candidates?.LookupWords(clause.Reading) is { } dictionaryWords)
        {
            foreach (var word in dictionaryWords) Consider(before, after, first, word, ref best, ref bestDistance);
        }

        if (IsHiraganaOrProlonged(clause.Reading))
        {
            Consider(before, after, first, CompositionText.ToKatakana(clause.Reading), ref best, ref bestDistance);
        }

        return best;
    }

    private static void Consider(ReadOnlySpan<char> before, ReadOnlySpan<char> after, string first, string? candidate, ref string? best, ref int bestDistance)
    {
        if (string.IsNullOrEmpty(candidate) || candidate == first) return;
        if (!IsEligible(candidate)) return;
        var distance = FindBestDistance(before, after, candidate);
        if (distance < 0) return;
        if (best is null || candidate.Length > best.Length || (candidate.Length == best.Length && distance < bestDistance))
        {
            best = candidate;
            bestDistance = distance;
        }
    }

    /// <summary>
    /// 文脈一致による引き上げの対象になる候補か。
    /// 半角カタカナや絵文字・記号を含まず、以下のいずれかを満たす候補だけを対象にする:
    /// <list type="bullet">
    /// <item>漢字・全角カタカナ・ASCII 英字を 2 文字以上含む（例: 齊藤・𠮷野家・ユーザー・問合せ）</item>
    /// <item>全体で 3 文字以上かつ漢字・全角カタカナ・ASCII 英字を 1 文字以上含む（例: 行なう・表わす）</item>
    /// </list>
    /// 1 文字の漢字（橋・箸）や 1 文字漢字 + 助詞（橋を・箸を）、ひらがなのみの語（こと・する）は誤爆を防ぐため除外する。
    /// </summary>
    internal static bool IsEligible(string candidate)
    {
        if (candidate.Length < 2) return false;
        var runeCount = 0;
        var contentRuneCount = 0;
        foreach (var rune in candidate.EnumerateRunes())
        {
            runeCount++;
            var v = rune.Value;
            // 半角カタカナは対象外
            if (v is >= 0xFF65 and <= 0xFF9F) return false;
            // 絵文字・装飾記号・異体字セレクタ (絵文字用) は対象外
            if (v is >= 0x1F000 and <= 0x1FAFF or >= 0x2600 and <= 0x27BF or 0xFE0F) return false;
            var category = Rune.GetUnicodeCategory(rune);
            if (category == UnicodeCategory.OtherSymbol) return false;

            if (IsKanji(v) || IsFullWidthKatakana(v) || (v is >= 'A' and <= 'Z' or >= 'a' and <= 'z'))
            {
                contentRuneCount++;
            }
        }
        return contentRuneCount >= 2 || (runeCount >= 3 && contentRuneCount >= 1);
    }

    /// <summary>
    /// <paramref name="before"/>（直前）または <paramref name="after"/>（直後）の中に、
    /// 文字種境界を満たして <paramref name="candidate"/> が現れる最小距離（キャレットからの文字数）を返す。見つからなければ -1。
    /// </summary>
    internal static int FindBestDistance(ReadOnlySpan<char> before, ReadOnlySpan<char> after, string candidate)
    {
        var best = -1;
        var candSpan = candidate.AsSpan();

        if (before.Length >= candSpan.Length)
        {
            var searchEnd = before.Length;
            while (searchEnd >= candSpan.Length)
            {
                var idx = before[..searchEnd].LastIndexOf(candSpan, StringComparison.Ordinal);
                if (idx < 0) break;
                if (IsBoundaryValid(before, idx, candSpan.Length))
                {
                    best = before.Length - (idx + candSpan.Length);
                    break;
                }
                searchEnd = idx + candSpan.Length - 1;
            }
        }

        if (after.Length >= candSpan.Length)
        {
            var searchStart = 0;
            while (searchStart <= after.Length - candSpan.Length)
            {
                var rel = after[searchStart..].IndexOf(candSpan, StringComparison.Ordinal);
                if (rel < 0) break;
                var idx = searchStart + rel;
                if (IsBoundaryValid(after, idx, candSpan.Length))
                {
                    if (best < 0 || idx < best) best = idx;
                    break;
                }
                searchStart = idx + 1;
            }
        }

        return best;
    }

    /// <summary>
    /// 候補が前後の文字に誤って部分一致していないか検証する。
    /// カタカナ語は「ユーザ」が「ユーザー」の中に部分一致しないよう、先頭・末尾の隣接文字がカタカナ・長音記号でないことを求める。
    /// 英数字語も同様に英数字の途中に部分一致しないことを求める。
    /// </summary>
    private static bool IsBoundaryValid(ReadOnlySpan<char> text, int index, int length)
    {
        var first = text[index];
        var last = text[index + length - 1];

        if (IsKatakanaOrProlonged(first) && index > 0 && IsKatakanaOrProlonged(text[index - 1])) return false;
        if (IsKatakanaOrProlonged(last) && index + length < text.Length && IsKatakanaOrProlonged(text[index + length])) return false;

        if (char.IsAsciiLetterOrDigit(first) && index > 0 && char.IsAsciiLetterOrDigit(text[index - 1])) return false;
        if (char.IsAsciiLetterOrDigit(last) && index + length < text.Length && char.IsAsciiLetterOrDigit(text[index + length])) return false;

        return true;
    }

    private static bool IsHiraganaOrProlonged(string text)
    {
        if (text.Length == 0) return false;
        foreach (var c in text)
        {
            if (c is not (>= '\u3041' and <= '\u3096' or 'ー')) return false;
        }
        return true;
    }

    private static bool IsKatakanaOrProlonged(char c) => c is >= '\u30A1' and <= '\u30FA' or 'ー';

    private static bool IsFullWidthKatakana(int value) => value is >= 0x30A1 and <= 0x30FA;

    private static bool IsKanji(int value) =>
        value is (>= 0x4E00 and <= 0x9FFF)
            or (>= 0x3400 and <= 0x4DBF)
            or (>= 0xF900 and <= 0xFAFF)
            or (>= 0x20000 and <= 0x2FA1F)
            or 0x3005 // 々
            or 0x3006 // 〆
            or 0x30F6; // ヶ
}
