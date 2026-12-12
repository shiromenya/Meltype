// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

using System.Text;
using System.Text.Json;
using Meltype.Config;
using Meltype.Detection;
using Meltype.Ime;
using Meltype.Learning;

namespace Meltype.Tests;

/// <summary>別の PC の学習データ・ユーザー辞書・定型文の合体 (<see cref="DataMerge"/>) と、同期フォルダーを介した同期 (<see cref="SyncFolder"/>)。</summary>
public static class DataMergeTests
{
    private static byte[] Utf8(string text) => Encoding.UTF8.GetBytes(text);

    private static string Text(byte[]? bytes) => Encoding.UTF8.GetString(bytes!).TrimStart('\uFEFF');

    private static Dictionary<string, ConversionHistory.Entry> Conversions(byte[]? bytes) =>
        JsonSerializer.Deserialize(Text(bytes), LearningJsonContext.Default.Conversions)!;

    [Fact]
    public static void Conversions_NewerWins_LocalOnlyAndRemoteOnlyAreKept_AndSecondMergeChangesNothing()
    {
        var local = Utf8("""{"はし":{"Text":"橋","Used":"2026-01-01T00:00:00Z"},"きょう":{"Text":"今日","Used":"2026-01-05T00:00:00Z"}}""");
        var remote = Utf8("""{"はし":{"Text":"箸","Used":"2026-01-03T00:00:00Z"},"きょう":{"Text":"京","Used":"2026-01-02T00:00:00Z"},"かみ":{"Text":"紙","Used":"2026-01-04T00:00:00Z"}}""");

        var merged = DataMerge.Merge("conversions.json", local, remote);

        var entries = Conversions(merged);
        Assert.Equal("箸", entries["はし"].Text, "新しく選んだ方");
        Assert.Equal("今日", entries["きょう"].Text, "今の方が新しければ今のまま");
        Assert.Equal("紙", entries["かみ"].Text, "今に無い読みは足す");
        Assert.True(DataMerge.Merge("conversions.json", merged, remote) is null, "同じ内容を合体し直しても変わらない");
    }

    [Fact]
    public static void Conversions_SameTime_ResultDoesNotDependOnOrder()
    {
        var a = Utf8("""{"はし":{"Text":"橋","Used":"2026-01-01T00:00:00Z"}}""");
        var b = Utf8("""{"はし":{"Text":"箸","Used":"2026-01-01T00:00:00Z"}}""");

        var aThenB = Conversions(DataMerge.Merge("conversions.json", a, b) ?? a);
        var bThenA = Conversions(DataMerge.Merge("conversions.json", b, a) ?? b);

        Assert.Equal(aThenB["はし"].Text, bThenA["はし"].Text, "同じ日時なら、どちらの PC でも同じ方になる");
    }

    [Fact]
    public static void Conversions_SkipsEntriesTheAppWouldNotLearn()
    {
        var remote = Utf8("""{"き":{"Text":"記","Used":"2026-01-01T00:00:00Z"},"ぬる":null,"あし":{"Text":null,"Used":"2026-01-01T00:00:00Z"}}""");

        Assert.True(DataMerge.Merge("conversions.json", null, remote) is null, "1 文字のかな・null は取り込まない (足すものが無ければ書かない)");
    }

    [Fact]
    public static void Languages_SameDirection_KeepsLargerCount_AndOppositeDirection_NewerWins()
    {
        var local = Utf8("""{"api":{"English":true,"Used":"2026-01-01T00:00:00Z","Count":2,"Explicit":false},"sushi":{"English":true,"Used":"2026-01-01T00:00:00Z","Count":1,"Explicit":false}}""");
        var remote = Utf8("""{"api":{"English":true,"Used":"2026-01-03T00:00:00Z","Count":5,"Explicit":true},"sushi":{"English":false,"Used":"2026-01-04T00:00:00Z","Count":1,"Explicit":false},"repo":{"English":true,"Used":"2026-01-02T00:00:00Z","Count":1,"Explicit":false}}""");

        var merged = DataMerge.Merge("languages.json", local, remote);

        var entries = JsonSerializer.Deserialize(Text(merged), LanguageJsonContext.Default.Languages)!;
        Assert.Equal(5, entries["api"].Count, "同じ向きの回数は多い方 (足し合わせない)");
        Assert.True(entries["api"].Explicit, "はっきり直したことは残る");
        Assert.True(!entries["sushi"].English, "向きが違えば新しい方");
        Assert.True(entries.ContainsKey("repo"), "今に無い語は足す");
        Assert.True(DataMerge.Merge("languages.json", merged, remote) is null, "合体し直しても変わらない (回数が増えない)");
    }

    [Fact]
    public static void Phrases_TakesLargerCountAndLaterUse_AndSecondMergeChangesNothing()
    {
        var local = Utf8("きょうは\t今日は天気がいい\t2\t100\nおはよう\tおはようございます\t1\t50\n");
        var remote = Utf8("きょうは\t今日は天気がいい\t5\t80\nありがとう\tありがとうございます\t3\t70\n");

        var merged = DataMerge.Merge("phrases.txt", local, remote);

        var lines = Text(merged).Split('\n', StringSplitOptions.RemoveEmptyEntries);
        Assert.True(lines.Contains("きょうは\t今日は天気がいい\t5\t100"), "回数は多い方、日時は新しい方");
        Assert.True(lines.Contains("おはよう\tおはようございます\t1\t50"), "今だけにあるものも残す");
        Assert.True(lines.Contains("ありがとう\tありがとうございます\t3\t70"), "今に無いものは足す");
        Assert.True(DataMerge.Merge("phrases.txt", merged, remote) is null, "合体し直しても変わらない");
    }

    [Fact]
    public static void Counts_TakesLargerCountPerWord()
    {
        var local = Utf8("""{"かんたん":{"easy":3,"simple":1}}""");
        var remote = Utf8("""{"かんたん":{"easy":1,"simple":4,"plain":1},"ふくざつ":{"complex":2}}""");

        var merged = DataMerge.Merge("translations.json", local, remote);

        var counts = JsonSerializer.Deserialize(Text(merged), LearningJsonContext.Default.Translations)!;
        Assert.Equal(3, counts["かんたん"]["easy"], "多い方");
        Assert.Equal(4, counts["かんたん"]["simple"], "多い方");
        Assert.Equal(1, counts["かんたん"]["plain"], "足りない語を足す");
        Assert.Equal(2, counts["ふくざつ"]["complex"], "足りない読みを足す");
        Assert.True(DataMerge.Merge("translations.json", merged, remote) is null, "合体し直しても変わらない");
    }

    [Fact]
    public static void FieldModes_KeepsLocalAnswer_AndAddsUnknownFields()
    {
        var local = Utf8("""{"app\tEdit":true}""");
        var remote = Utf8("""{"app\tEdit":false,"chat\tInput":false}""");

        var merged = DataMerge.Merge("fieldmodes.json", local, remote);

        var modes = JsonSerializer.Deserialize(Text(merged), LearningJsonContext.Default.FieldModes)!;
        Assert.True(modes["app\tEdit"], "覚えている入力欄は今のまま");
        Assert.True(!modes["chat\tInput"], "知らない入力欄は足す");
    }

    [Fact]
    public static void UserDictionary_AddsMissingWords_KeepsLocalLines_AndSkipsUnusableLines()
    {
        var local = Utf8("# 自分の辞書\nゆきしろ\t雪代\t人名\n");
        var remote = Utf8("ゆきしろ\t雪代\t名詞\nふゆき\t冬樹\nくろ\t黒\n# 別の PC のコメント\nかんじ\t漢字\n漢字読み\t本\n");

        var merged = DataMerge.Merge("userdict.txt", local, remote);

        var lines = Text(merged).Split('\n', StringSplitOptions.RemoveEmptyEntries);
        Assert.True(lines.Contains("# 自分の辞書") && lines.Contains("ゆきしろ\t雪代\t人名"), "今の行 (コメント・品詞) はそのまま");
        Assert.Equal(1, lines.Count(l => l.StartsWith("ゆきしろ\t", StringComparison.Ordinal)), "同じ読みと語は足さない");
        Assert.True(lines.Contains("ふゆき\t冬樹") && lines.Contains("かんじ\t漢字"), "無い語は足す");
        Assert.True(!lines.Any(l => l.StartsWith("漢字読み", StringComparison.Ordinal)), "読みがかなでない行は足さない");
        Assert.True(!lines.Contains("# 別の PC のコメント"), "別の PC のコメントは足さない");
        Assert.True(DataMerge.Merge("userdict.txt", merged, remote) is null, "合体し直しても変わらない");
    }

    [Fact]
    public static void Snippets_KeepsLocalBody_AndAddsMissingNames()
    {
        var local = Utf8("""{"ty":"こんにちは"}""");
        var remote = Utf8("""{"ty":"どうも","sig":"山田","署名":"無効な名前"}""");

        var merged = DataMerge.Merge("snippets.json", local, remote);

        var snippets = JsonSerializer.Deserialize<Dictionary<string, string>>(Text(merged))!;
        Assert.Equal("こんにちは", snippets["ty"], "同じ名前は今のもの");
        Assert.Equal("山田", snippets["sig"], "無い名前は足す");
        Assert.True(!snippets.ContainsKey("署名"), "使えない名前は足さない");
        Assert.True(DataMerge.Merge("snippets.json", merged, remote) is null, "合体し直しても変わらない");
    }

    [Fact]
    public static void Merge_NeverOverwritesWhatItCannotRead()
    {
        var good = Utf8("""{"はし":{"Text":"箸","Used":"2026-01-03T00:00:00Z"}}""");
        var broken = Utf8("{ これは壊れている");

        Assert.True(DataMerge.Merge("conversions.json", broken, good) is null, "今のファイルが壊れていたら、書き換えない");
        Assert.True(DataMerge.Merge("conversions.json", good, broken) is null, "相手のファイルが壊れていたら、取り込まない");
        Assert.True(DataMerge.Merge("conversions.json", good, [0xFF, 0xFE, 0x00]) is null, "UTF-8 として読めなければ取り込まない");
    }

    [Fact]
    public static void MergeBackup_MergesOnlyLearningData_NotSettingsOrDictionaries()
    {
        using var directory = new TempDirectory();
        directory.Write("source/config.json", "{\"Mode\":\"Keyboard\"}");
        directory.Write("source/conversions.json", """{"はし":{"Text":"箸","Used":"2026-01-03T00:00:00Z"}}""");
        directory.Write("source/dictionaries/candidates.txt", "てすと テスト\n");
        directory.Write("target/config.json", "{\"Mode\":\"Tsf\"}");
        var (content, _) = Backup.Create(directory.File("source"), "test");

        var changed = DataMerge.MergeBackup(Backup.Read(content), directory.File("target"));

        Assert.Equal(1, changed.Count, "学習データだけ合体する");
        Assert.Equal("conversions.json", changed[0], "合体したファイルの名前");
        Assert.Equal("{\"Mode\":\"Tsf\"}", File.ReadAllText(directory.File("target/config.json")), "設定は PC ごとなので変えない");
        Assert.True(!File.Exists(directory.File("target/dictionaries/candidates.txt")), "dictionaries/ は合体しない");
    }

    [Fact]
    public static void SyncFolder_TwoComputersConvergeThroughTheFolder_AndStopWritingWhenNothingChanges()
    {
        using var directory = new TempDirectory();
        var a = directory.File("pc-a");
        var b = directory.File("pc-b");
        var sync = directory.File("cloud");
        directory.Write("pc-a/conversions.json", """{"はし":{"Text":"箸","Used":"2026-01-03T00:00:00Z"}}""");
        directory.Write("pc-a/config.json", "{\"Mode\":\"Tsf\"}");
        directory.Write("pc-b/conversions.json", """{"かみ":{"Text":"紙","Used":"2026-01-04T00:00:00Z"}}""");
        directory.Write("pc-b/userdict.txt", "ふゆき\t冬樹\n");

        var first = SyncFolder.Sync(a, sync, "test");
        Assert.Equal(0, first.Devices, "最初の PC は、読むほかの PC のファイルが無い");
        var second = SyncFolder.Sync(b, sync, "test");
        Assert.Equal(1, second.Devices, "2 台目は 1 台目のファイルを読む");
        Assert.True(second.Changed.Contains("conversions.json"), "1 台目の学習を合体する");
        var third = SyncFolder.Sync(a, sync, "test");
        Assert.True(third.Changed.Contains("conversions.json") && third.Changed.Contains("userdict.txt"), "2 台目で増えた分を 1 台目も受け取る");

        Assert.True(Conversions(File.ReadAllBytes(Path.Combine(a, "conversions.json"))).Count == 2, "1 台目に両方ある");
        Assert.True(Conversions(File.ReadAllBytes(Path.Combine(b, "conversions.json"))).Count == 2, "2 台目に両方ある");
        Assert.Equal("ふゆき\t冬樹", File.ReadAllText(Path.Combine(a, "userdict.txt")).Trim(), "ユーザー辞書も届く");
        Assert.Equal("{\"Mode\":\"Tsf\"}", File.ReadAllText(Path.Combine(a, "config.json")), "設定は同期しない");
        Assert.Equal(2, Directory.GetFiles(sync, "*" + SyncFolder.Extension).Length, "PC ごとに自分のファイルだけを書く");
        Assert.True(!Directory.GetFiles(sync).Any(f => f.EndsWith("config.json", StringComparison.Ordinal)), "設定は同期フォルダーに置かない");

        var ownFile = Directory.GetFiles(sync, "*" + SyncFolder.Extension).Select(f => (f, File.GetLastWriteTimeUtc(f))).ToList();
        Thread.Sleep(20);
        var settled = SyncFolder.Sync(b, sync, "test");
        Assert.Equal(0, settled.Changed.Count, "もう合体するものが無い");
        foreach (var (file, time) in ownFile.Where(f => !f.f.Contains(SyncFolder.DeviceId(a), StringComparison.Ordinal)))
        {
            Assert.Equal(time, File.GetLastWriteTimeUtc(file), "中身が変わらなければ、同期フォルダーのファイルを書き直さない");
        }
    }

    [Fact]
    public static void SyncFolder_SkipsBrokenFiles_AndKeepsDeviceIdPerComputer()
    {
        using var directory = new TempDirectory();
        var a = directory.File("pc-a");
        var sync = directory.File("cloud");
        directory.Write("pc-a/conversions.json", """{"はし":{"Text":"箸","Used":"2026-01-03T00:00:00Z"}}""");
        directory.Write("cloud/broken" + SyncFolder.Extension, "{ クラウドの同期の途中の壊れたファイル");
        directory.Write("cloud/other.txt", "同期の対象でないファイル");

        var result = SyncFolder.Sync(a, sync, "test");

        Assert.Equal(0, result.Devices, "壊れたファイルは読まない");
        Assert.Equal(SyncFolder.DeviceId(a), SyncFolder.DeviceId(a), "この PC の ID は変わらない");
        Assert.True(File.Exists(Path.Combine(sync, SyncFolder.DeviceId(a) + SyncFolder.Extension)), "自分のファイルは書く");
        Assert.True(!Backup.Read(File.ReadAllBytes(Path.Combine(sync, SyncFolder.DeviceId(a) + SyncFolder.Extension))).Files.Any(f => f.Name == "sync-id.txt"), "PC の ID は同期フォルダーに入れない");
    }
}
