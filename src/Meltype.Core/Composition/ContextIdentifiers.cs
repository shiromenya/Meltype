// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

namespace Meltype.Composition;

/// <summary>
/// 入力欄の前後の文章（PrecedingText / FollowingText）にすでに現れている英字の単語やプログラム識別子を抽出し、
/// 学習や辞書登録なしで予測変換の候補として提案する。
/// </summary>
internal static class ContextIdentifiers
{
    private const int MaxWindowChars = 2000;
    private const int MinTokenLength = 4;
    private const int MaxTokenLength = 64;
    private const int MaxAcronymRawLength = 6;
    private const int DefaultMaxCount = 3;

    /// <summary>
    /// 打ちかけの英字・識別子断片 <paramref name="raw"/> に対し、前後の文脈から前方一致または語頭略語一致する識別子を返す。
    /// 優先順は「前方一致 → 語頭略語一致」、同じ種類ではキャレットに近いものを優先する。
    /// </summary>
    internal static IReadOnlyList<string> Predict(string raw, string? before, string? after, int maxCount = DefaultMaxCount)
    {
        if (raw.Length < 2 || raw.Length > MaxTokenLength || !IsValidQuery(raw)) return [];
        if (string.IsNullOrEmpty(before) && string.IsNullOrEmpty(after)) return [];

        var beforeSpan = string.IsNullOrEmpty(before)
            ? ReadOnlySpan<char>.Empty
            : before.Length > MaxWindowChars ? before.AsSpan(before.Length - MaxWindowChars) : before.AsSpan();
        var afterSpan = string.IsNullOrEmpty(after)
            ? ReadOnlySpan<char>.Empty
            : after.Length > MaxWindowChars ? after.AsSpan(0, MaxWindowChars) : after.AsSpan();

        var distances = new Dictionary<string, int>(StringComparer.Ordinal);
        Collect(beforeSpan, fromEnd: true, distances);
        Collect(afterSpan, fromEnd: false, distances);
        if (distances.Count == 0) return [];

        var allowAcronym = raw.Length <= MaxAcronymRawLength && raw.All(char.IsAsciiLetter);
        var matches = new List<(string Text, int Kind, int Distance)>();
        foreach (var (token, distance) in distances)
        {
            if (token.Equals(raw, StringComparison.Ordinal)) continue;
            if (token.StartsWith(raw, StringComparison.OrdinalIgnoreCase))
            {
                matches.Add((token, 0, distance));
            }
            else if (allowAcronym && MatchesAcronym(token, raw))
            {
                matches.Add((token, 1, distance));
            }
        }

        if (matches.Count == 0) return [];
        matches.Sort((a, b) =>
        {
            var kind = a.Kind.CompareTo(b.Kind);
            if (kind != 0) return kind;
            var dist = a.Distance.CompareTo(b.Distance);
            return dist != 0 ? dist : a.Text.Length.CompareTo(b.Text.Length);
        });

        var count = Math.Min(maxCount, matches.Count);
        var result = new List<string>(count);
        for (var i = 0; i < count; i++) result.Add(matches[i].Text);
        return result;
    }

    private static void Collect(ReadOnlySpan<char> text, bool fromEnd, Dictionary<string, int> distances)
    {
        var i = 0;
        while (i < text.Length)
        {
            while (i < text.Length && !IsTokenChar(text[i])) i++;
            var start = i;
            while (i < text.Length && IsTokenChar(text[i])) i++;
            var end = i;

            // 箇条書きのハイフン (-foo) などは両端から落とす
            while (start < end && text[start] == '-') start++;
            while (end > start && text[end - 1] == '-') end--;

            var length = end - start;
            if (length < MinTokenLength || length > MaxTokenLength) continue;
            var token = text.Slice(start, length);
            if (!IsEligibleToken(token)) continue;

            var distance = fromEnd ? text.Length - end : start;
            var str = token.ToString();
            if (!distances.TryGetValue(str, out var existing) || distance < existing) distances[str] = distance;
        }
    }

    private static bool IsValidQuery(string raw)
    {
        var hasLetter = false;
        foreach (var c in raw)
        {
            if (!IsTokenChar(c)) return false;
            if (char.IsAsciiLetter(c)) hasLetter = true;
        }
        return hasLetter;
    }

    private static bool IsTokenChar(char c) => char.IsAsciiLetterOrDigit(c) || c is '_' or '-';

    private static bool IsEligibleToken(ReadOnlySpan<char> token)
    {
        var letters = 0;
        var hasUpper = false;
        var hasLower = false;
        var hasSeparator = false;
        foreach (var c in token)
        {
            if (char.IsAsciiLetterUpper(c)) { letters++; hasUpper = true; }
            else if (char.IsAsciiLetterLower(c)) { letters++; hasLower = true; }
            else if (c is '_' or '-') hasSeparator = true;
        }
        if (letters < 2) return false;
        // 識別子（CamelCase / snake_case / kebab-case）または 5 文字以上の英単語を対象にする
        return (hasUpper && hasLower) || hasSeparator || token.Length >= 5;
    }

    /// <summary>
    /// CamelCase の大文字境界（UserAuthenticationService → uas）または _ / - 区切りの語頭（fetch_order_history → foh）に
    /// 先頭から一致するか判定する（2 語以上に分かれる識別子のみ対象）。
    /// </summary>
    internal static bool MatchesAcronym(string candidate, string query)
    {
        Span<char> initials = stackalloc char[MaxTokenLength];
        var count = 0;
        for (var i = 0; i < candidate.Length; i++)
        {
            var c = candidate[i];
            if (!char.IsAsciiLetter(c)) continue;
            var isSegmentStart = i == 0
                || candidate[i - 1] is '_' or '-'
                || (char.IsAsciiLetterUpper(c) && (char.IsAsciiLetterLower(candidate[i - 1]) || char.IsAsciiDigit(candidate[i - 1])
                    || (char.IsAsciiLetterUpper(candidate[i - 1]) && i + 1 < candidate.Length && char.IsAsciiLetterLower(candidate[i + 1]))));
            if (isSegmentStart) initials[count++] = char.ToLowerInvariant(c);
        }
        if (count < 2 || query.Length > count) return false;
        for (var i = 0; i < query.Length; i++)
        {
            if (initials[i] != char.ToLowerInvariant(query[i])) return false;
        }
        return true;
    }
}
