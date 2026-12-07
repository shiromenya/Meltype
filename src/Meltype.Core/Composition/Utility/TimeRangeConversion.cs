// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

using System.Globalization;
using System.Text.RegularExpressions;

namespace Meltype.Composition.Utility;

/// <summary>
/// 時刻範囲と所要時間の変換 (14:35-15:10・1435-1510・1435~1510 → 14:35〜15:10 (35分) / 14:35→15:10 (35分) …)、
/// および 4 桁時刻の発着表記 (1435はつ → 14:35発、1510ちゃく → 15:10着)。
/// 4 桁のハイフン区切り (1435-1510) は引き算や番号かもしれないので、SlashDateConversion と同じく打ったまま・計算の結果より後ろに出す。
/// ありえない時刻 (25:00 や 14:99) や同じ時刻同士 (10:00-10:00) には出さない。
/// </summary>
internal sealed partial class TimeRangeConversion : IUtilityConversion
{
    [GeneratedRegex(@"^(?<sh>[0-9]{1,2}):(?<sm>[0-9]{2})(?<sep>[-~])(?<eh>[0-9]{1,2}):(?<em>[0-9]{2})$")]
    private static partial Regex ColonRange();

    [GeneratedRegex(@"^(?<sh>[0-9]{2})(?<sm>[0-9]{2})(?<sep>[-~])(?<eh>[0-9]{2})(?<em>[0-9]{2})$")]
    private static partial Regex CompactRange();

    [GeneratedRegex(@"^(?<h>[0-9０-９]{2})(?<m>[0-9０-９]{2})(?<kind>はつ|ちゃく)$")]
    private static partial Regex DepartureArrivalReading();

    public UtilityCandidates? Convert(UtilityInput input)
    {
        if (input.Reading is { } reading && DepartureArrivalReading().Match(reading) is { Success: true } da)
        {
            var hour = UtilityConversions.Number(da.Groups["h"].Value);
            var minute = UtilityConversions.Number(da.Groups["m"].Value);
            if (!IsValidStartTime(hour, minute)) return null;
            var suffix = da.Groups["kind"].Value == "はつ" ? "発" : "着";
            return UtilityCandidates.Rankable("time-departure-arrival",
                [("HH:mm", $"{hour:D2}:{minute:D2}{suffix}"), ("H時m分", $"{hour}時{minute}分{suffix}")]);
        }

        if (input.Text.KanaInput || input.Text.Mode != DisplayMode.Auto) return null;
        var raw = CompositionText.Raw(input.Text);
        if (!TryParseRange(raw, out var sh, out var sm, out var eh, out var em, out var rawFirst)) return null;

        var startMinutes = sh * 60 + sm;
        var endMinutes = eh * 60 + em;
        if (startMinutes == endMinutes) return null;
        var diff = endMinutes > startMinutes ? endMinutes - startMinutes : endMinutes + 24 * 60 - startMinutes;

        var startText = $"{sh:D2}:{sm:D2}";
        var endText = $"{eh:D2}:{em:D2}";
        var duration = FormatDuration(diff);
        string[] formatted =
        [
            $"{startText}〜{endText} ({duration})",
            $"{startText}→{endText} ({duration})",
            $"{startText}〜{endText}",
            $"{startText}→{endText}",
            duration,
        ];
        List<string> candidates = rawFirst ? [raw, .. formatted] : [.. formatted, raw];
        return new(candidates, UtilityPlacement.Replace);
    }

    private static bool TryParseRange(string raw, out int sh, out int sm, out int eh, out int em, out bool rawFirst)
    {
        sh = sm = eh = em = 0;
        rawFirst = false;
        Match match;
        if (ColonRange().Match(raw) is { Success: true } colon)
        {
            match = colon;
        }
        else if (CompactRange().Match(raw) is { Success: true } compact)
        {
            match = compact;
            rawFirst = compact.Groups["sep"].Value == "-";
        }
        else
        {
            return false;
        }

        sh = int.Parse(match.Groups["sh"].Value, CultureInfo.InvariantCulture);
        sm = int.Parse(match.Groups["sm"].Value, CultureInfo.InvariantCulture);
        eh = int.Parse(match.Groups["eh"].Value, CultureInfo.InvariantCulture);
        em = int.Parse(match.Groups["em"].Value, CultureInfo.InvariantCulture);
        return IsValidStartTime(sh, sm) && IsValidEndTime(eh, em);
    }

    private static bool IsValidStartTime(int hour, int minute) => hour is >= 0 and <= 23 && minute is >= 0 and <= 59;

    private static bool IsValidEndTime(int hour, int minute) => IsValidStartTime(hour, minute) || hour == 24 && minute == 0;

    internal static string FormatDuration(int totalMinutes)
    {
        var hours = totalMinutes / 60;
        var minutes = totalMinutes % 60;
        if (hours == 0) return $"{minutes}分";
        if (minutes == 0) return $"{hours}時間";
        return $"{hours}時間{minutes}分";
    }
}
