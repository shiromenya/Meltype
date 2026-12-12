// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

using System.Text;
using System.Text.Json;
using Meltype.Config;
using Meltype.Detection;
using Meltype.Dictionary;
using Meltype.Learning;
using Meltype.Libraries.Chars;

namespace Meltype.Ime;

/// <summary>
/// 別の PC の学習データ・ユーザー辞書・定型文を、今のデータに合体 (マージ) して取り込む。
/// <see cref="BackupContents.Restore"/> は今のファイルを置き換えるが、こちらは今の内容を消さずに、足りない分・新しい分だけを足す。
/// 合体の規則 (同じ内容を何度合体しても、2 回目からは何も変わらない):
/// 選び直した変換・英字 / かなに直した語 = 同じ読み・語は新しく使った方 (同じ日時なら文字の大きい方)。回数は多い方。
/// 予測変換の語句・選んだ英訳・書式 = 同じ読み・語の回数は多い方、最後に使った日時は新しい方。
/// 入力欄ごとの入力モード = 今のものを残し、無い入力欄だけ足す。
/// ユーザー辞書・定型文 = 今のものを残し、無い語・名前だけ足す。
/// 消した語は合体しても戻ってくる (どの PC で消したかは記録していない)。
/// 設定 (config.json)・state.json・dictionaries/ は PC ごとに違うので合体しない。
/// </summary>
public static class DataMerge
{
    /// <summary>合体するデータフォルダーのファイル。</summary>
    private static readonly string[] Names =
    [
        "conversions.json", "languages.json", "phrases.txt", "translations.json", "utility-formats.json",
        "fieldmodes.json", "userdict.txt", "snippets.json",
    ];

    /// <summary>1 つの合体するファイルの大きさの上限 (同期フォルダーに置かれた、人から受け取ったファイルで、メモリを使い切らないため)。</summary>
    internal const long MaxFileLength = 64L * 1024 * 1024;

    public static bool IsMergeable(string name) => Names.Contains(name, StringComparer.Ordinal);

    /// <summary>
    /// バックアップの中身 (<see cref="Backup.Read"/>) を、データフォルダーに合体する。合体して中身が変わったファイルの名前を返す。
    /// 合体しない名前のファイル・読めない中身は飛ばす (今のファイルが読めないときも、上書きしない)。
    /// ファイルを書けなければ IOException。
    /// </summary>
    public static IReadOnlyList<string> MergeBackup(BackupContents backup, string dataDirectory) => MergeInto(dataDirectory, backup.Files);

    internal static IReadOnlyList<string> MergeInto(string dataDirectory, IEnumerable<(string Name, byte[] Bytes)> files)
    {
        var changed = new List<string>();
        foreach (var (name, bytes) in files)
        {
            if (!IsMergeable(name)) continue;
            var path = Path.Combine(dataDirectory, name);
            byte[]? local;
            try
            {
                local = File.Exists(path) ? File.ReadAllBytes(path) : null;
            }
            catch (Exception ex) when (DataFile.IsFileError(ex))
            {
                Diagnostics.Log.Warn($"{name} を読めないので、合体しません: {ex.Message}");
                continue;
            }
            if (Merge(name, local, bytes) is not { } merged) continue;
            DataFile.Write(path, temp => File.WriteAllBytes(temp, merged));
            changed.Add(name);
        }
        return changed;
    }

    /// <summary>
    /// local (無ければ null) に remote を合体した中身。変わらないとき・どちらかが読めないときは null。
    /// 今のファイルが読めないときに、読めた方で置き換えてしまわないよう、どちらが読めなくても書かない。
    /// </summary>
    internal static byte[]? Merge(string name, byte[]? local, byte[] remote)
    {
        try
        {
            var localText = local is null ? null : Decode(local);
            var remoteText = Decode(remote);
            var merged = name switch
            {
                "conversions.json" => MergeConversions(localText, remoteText),
                "languages.json" => MergeLanguages(localText, remoteText),
                "phrases.txt" => MergePhrases(localText, remoteText),
                "translations.json" or "utility-formats.json" => MergeCounts(localText, remoteText),
                "fieldmodes.json" => MergeFieldModes(localText, remoteText),
                "userdict.txt" => MergeUserDictionary(localText, remoteText),
                "snippets.json" => MergeSnippets(localText, remoteText),
                _ => null,
            };
            return merged is null ? null : Encode(name, merged);
        }
        catch (Exception ex) when (DataFile.IsBrokenContent(ex))
        {
            Diagnostics.Log.Warn($"{name} の中身を読めないので、合体しません: {ex.Message}");
            return null;
        }
    }

    private static string Decode(byte[] bytes)
    {
        using var reader = new StreamReader(new MemoryStream(bytes), new UTF8Encoding(false, throwOnInvalidBytes: true), detectEncodingFromByteOrderMarks: true);
        return reader.ReadToEnd();
    }

    // アプリが保存するときの形に合わせる: 学習データの JSON は BOM なし、予測変換・定型文・ユーザー辞書は BOM 付き
    private static byte[] Encode(string name, string text)
    {
        var bom = name is "phrases.txt" or "snippets.json" or "userdict.txt";
        return [.. bom ? Encoding.UTF8.GetPreamble() : [], .. new UTF8Encoding(false).GetBytes(text)];
    }

    /// <summary>後に使った方か。同じ日時なら、どの順番で合体しても同じ結果になるよう文字の大きい方。</summary>
    private static bool IsNewer(DateTime used, string text, DateTime otherUsed, string otherText) =>
        used > otherUsed || used == otherUsed && string.CompareOrdinal(text, otherText) > 0;

    /// <summary>上限を超えたら、アプリが覚えるときと同じに、古いものから 1 割を超えて忘れる。</summary>
    private static void Trim<T>(Dictionary<string, T> entries, int max, Func<T, DateTime> used)
    {
        if (entries.Count <= max) return;
        foreach (var key in entries.OrderBy(e => used(e.Value)).Take(entries.Count - max * 9 / 10).Select(e => e.Key).ToList()) entries.Remove(key);
    }

    private static string? Changed(string before, string after) => before == after ? null : after;

    // ---- 選び直した変換 (conversions.json)

    private static Dictionary<string, ConversionHistory.Entry> ReadConversions(string? text)
    {
        var entries = new Dictionary<string, ConversionHistory.Entry>(StringComparer.Ordinal);
        if (text is null) return entries;
        var loaded = JsonSerializer.Deserialize(text, LearningJsonContext.Default.Conversions);
        // アプリが読むときと同じ規則で選ぶ (覚えない読み・日時や版から作る語・null は取り込まない)
        if (loaded is not null)
            foreach (var (reading, entry) in loaded)
                if (entry?.Text is not null && ConversionHistory.IsLearnableReading(reading) && !StaleWords.IsStale(reading, entry.Text))
                    entries[ConversionHistory.TypedSymbolReading(reading)] = entry;
        return entries;
    }

    private static string? MergeConversions(string? local, string remote)
    {
        var entries = ReadConversions(local);
        var before = JsonSerializer.Serialize(entries, LearningJsonContext.Default.Conversions);
        foreach (var (reading, entry) in ReadConversions(remote))
        {
            if (!entries.TryGetValue(reading, out var own) || IsNewer(entry.Used, entry.Text, own.Used, own.Text)) entries[reading] = entry;
        }
        Trim(entries, ConversionHistory.MaxEntries, e => e.Used);
        return Changed(before, JsonSerializer.Serialize(entries, LearningJsonContext.Default.Conversions));
    }

    // ---- 英字 / かなに直した語 (languages.json)

    private static Dictionary<string, LanguageMemory.Entry> ReadLanguages(string? text)
    {
        var entries = new Dictionary<string, LanguageMemory.Entry>(StringComparer.Ordinal);
        if (text is null) return entries;
        if (JsonSerializer.Deserialize(text, LanguageJsonContext.Default.Languages) is { } loaded)
            foreach (var (word, entry) in loaded)
                if (entry is not null) entries[word] = entry;
        return entries;
    }

    private static string? MergeLanguages(string? local, string remote)
    {
        var entries = ReadLanguages(local);
        var before = JsonSerializer.Serialize(entries, LanguageJsonContext.Default.Languages);
        foreach (var (word, entry) in ReadLanguages(remote))
        {
            if (!entries.TryGetValue(word, out var own))
            {
                entries[word] = entry;
            }
            else if (own.English == entry.English)
            {
                // 同じ向きに直した回数は、数え直さずに多い方 (同じ内容を何度合体しても増えない)
                own.Count = Math.Max(Math.Max(1, own.Count), Math.Max(1, entry.Count));
                own.Explicit |= entry.Explicit;
                if (entry.Used > own.Used) own.Used = entry.Used;
            }
            else if (entry.Used > own.Used || entry.Used == own.Used && entry.English)
            {
                entries[word] = entry;
            }
        }
        Trim(entries, LanguageMemory.MaxEntries, e => e.Used);
        return Changed(before, JsonSerializer.Serialize(entries, LanguageJsonContext.Default.Languages));
    }

    // ---- 予測変換の語句 (phrases.txt)

    private static Dictionary<(string Reading, string Text), (int Count, long Used)> ReadPhrases(string? text)
    {
        var entries = new Dictionary<(string Reading, string Text), (int Count, long Used)>();
        if (text is null) return entries;
        foreach (var line in text.ReplaceLineEndings("\n").Split('\n'))
        {
            var parts = line.Split('\t');
            if (parts.Length < 4 || parts[0].Length == 0 || parts[1].Length == 0) continue;
            if (!int.TryParse(parts[2], out var count) || !long.TryParse(parts[3], out var used)) continue;
            if (StaleWords.IsStale(parts[0], parts[1])) continue;
            entries[(parts[0], parts[1])] = (Math.Max(1, count), used);
        }
        return entries;
    }

    private static string WritePhrases(Dictionary<(string Reading, string Text), (int Count, long Used)> entries) =>
        string.Concat(entries.Select(e => $"{e.Key.Reading}\t{e.Key.Text}\t{e.Value.Count}\t{e.Value.Used}\n"));

    private static string? MergePhrases(string? local, string remote)
    {
        var entries = ReadPhrases(local);
        var before = WritePhrases(entries);
        foreach (var (key, value) in ReadPhrases(remote))
        {
            entries[key] = entries.TryGetValue(key, out var own) ? (Math.Max(own.Count, value.Count), Math.Max(own.Used, value.Used)) : value;
        }
        if (entries.Count > PhraseHistory.MaxEntries)
        {
            foreach (var key in entries.OrderBy(e => e.Value.Used).Take(entries.Count - PhraseHistory.MaxEntries * 9 / 10).Select(e => e.Key).ToList()) entries.Remove(key);
        }
        return Changed(before, WritePhrases(entries));
    }

    // ---- 選んだ英訳・ユーティリティ変換の書式 (translations.json・utility-formats.json)

    private static Dictionary<string, Dictionary<string, int>> ReadCounts(string? text)
    {
        var counts = new Dictionary<string, Dictionary<string, int>>(StringComparer.Ordinal);
        if (text is null) return counts;
        if (JsonSerializer.Deserialize(text, LearningJsonContext.Default.Translations) is { } loaded)
            foreach (var (key, value) in loaded)
                if (value is not null) counts[key] = value;
        return counts;
    }

    private static string? MergeCounts(string? local, string remote)
    {
        var counts = ReadCounts(local);
        var before = JsonSerializer.Serialize(counts, LearningJsonContext.Default.Translations);
        foreach (var (key, words) in ReadCounts(remote))
        {
            if (!counts.TryGetValue(key, out var own)) counts[key] = own = new(StringComparer.Ordinal);
            foreach (var (word, count) in words) own[word] = Math.Max(own.GetValueOrDefault(word), count);
        }
        return Changed(before, JsonSerializer.Serialize(counts, LearningJsonContext.Default.Translations));
    }

    // ---- 入力欄ごとの入力モード (fieldmodes.json)

    private static Dictionary<string, bool> ReadFieldModes(string? text)
    {
        var modes = new Dictionary<string, bool>(StringComparer.Ordinal);
        if (text is null) return modes;
        if (JsonSerializer.Deserialize(text, LearningJsonContext.Default.FieldModes) is { } loaded)
            foreach (var (key, value) in loaded) modes[key] = value;
        return modes;
    }

    private static string? MergeFieldModes(string? local, string remote)
    {
        var modes = ReadFieldModes(local);
        var before = JsonSerializer.Serialize(modes, LearningJsonContext.Default.FieldModes);
        foreach (var (key, value) in ReadFieldModes(remote)) modes.TryAdd(key, value);
        // 上限を超えたら、足した順の古いものから忘れる (アプリが覚え直すときと同じ)
        if (modes.Count > FieldModes.MaxEntries) modes = new(modes.Skip(modes.Count - FieldModes.MaxEntries), StringComparer.Ordinal);
        return Changed(before, JsonSerializer.Serialize(modes, LearningJsonContext.Default.FieldModes));
    }

    // ---- ユーザー辞書 (userdict.txt)

    /// <summary>行の「読み」と「語」。ユーザー辞書に入る行でなければ null (空行・コメント)。</summary>
    private static (string Reading, string Word)? KeyOf(string line)
    {
        if (line.Length == 0 || line[0] is '!' or '#') return null;
        var fields = line.Split('\t');
        return fields.Length < 2 ? null : (KanaChars.ToHiragana(fields[0].Trim()), fields[1].Trim());
    }

    private static string? MergeUserDictionary(string? local, string remote)
    {
        var lines = (local ?? "").ReplaceLineEndings("\n").Split('\n').ToList();
        // 末尾の改行で増える空行は、足すときに邪魔なので外す
        while (lines.Count > 0 && lines[^1].Length == 0) lines.RemoveAt(lines.Count - 1);
        var known = lines.Select(KeyOf).Where(k => k is not null).Select(k => k!.Value).ToHashSet();
        var added = 0;
        foreach (var line in remote.ReplaceLineEndings("\n").Split('\n'))
        {
            if (KeyOf(line) is not { } key || known.Contains(key)) continue;
            // 取り込みと同じ規則で、使えない語 (読みがかなでない・制御文字を含む) は足さない
            var bytes = Encoding.UTF8.GetBytes(line);
            if (UserDictionaryFile.Parse(bytes).Words.Count != 1) continue;
            known.Add(key);
            lines.Add(line);
            added++;
        }
        return added == 0 ? null : string.Join('\n', lines) + "\n";
    }

    // ---- 定型文 (snippets.json)

    private static Dictionary<string, string> ReadSnippets(string? text)
    {
        var snippets = new Dictionary<string, string>(StringComparer.Ordinal);
        if (text is null) return snippets;
        foreach (var (name, body) in SnippetStore.Parse(text)) snippets[name] = body;
        return snippets;
    }

    private static string WriteSnippets(Dictionary<string, string> snippets) =>
        JsonSerializer.Serialize(snippets.OrderBy(s => s.Key, StringComparer.Ordinal).ToDictionary(s => s.Key, s => s.Value), SnippetJsonContext.Default.Snippets);

    private static string? MergeSnippets(string? local, string remote)
    {
        var snippets = ReadSnippets(local);
        var before = WriteSnippets(snippets);
        // 同じ名前は今のものを残す (どちらが新しいか分からない)
        foreach (var (name, body) in ReadSnippets(remote)) snippets.TryAdd(name, body);
        return Changed(before, WriteSnippets(snippets));
    }
}
