// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

using System.Text.RegularExpressions;
using Meltype.Config;

namespace Meltype.Ime;

/// <summary>
/// 同期フォルダー (OneDrive・iCloud Drive・Dropbox など、使っているクラウドの同期するフォルダー) を介した、PC どうしの学習データ・ユーザー辞書・定型文の同期。
/// Meltype 自身はネットワークに繋がず、フォルダーの中のファイルを読み書きするだけで、クラウドへの転送はそのフォルダーを同期するソフトが行う。
/// PC ごとに自分専用のファイル (&lt;PC の ID&gt;.meltype-sync) だけを書き、ほかの PC のファイルは読むだけにする。
/// 同じファイルを 2 台が書かないので、クラウドの同期で書き換えが衝突しない。
/// ほかの PC のファイルは <see cref="DataMerge"/> の規則で今のデータに合体し、合体した結果を自分のファイルに書く。
/// 設定・dictionaries/ は PC ごとに違うので同期しない。
/// </summary>
public static class SyncFolder
{
    /// <summary>同期フォルダーに置く、PC ごとのファイルの拡張子 (形式は <see cref="Backup"/> と同じ)。</summary>
    public const string Extension = ".meltype-sync";

    /// <summary>この PC の ID を書くデータフォルダーのファイル。別の PC に同じ ID が移らないよう、バックアップには入れない。</summary>
    private const string DeviceIdFileName = "sync-id.txt";

    /// <summary>同期した結果。Devices は読んだほかの PC のファイルの数、Changed は合体して中身が変わった、このデータフォルダーのファイル。</summary>
    public sealed record Result(int Devices, IReadOnlyList<string> Changed);

    /// <summary>
    /// ほかの PC のファイルを合体し、この PC のファイルを書く。syncDirectory が無ければ作る。
    /// ほかの PC のファイルが壊れていた・読めなかったら、そのファイルだけ飛ばす。syncDirectory に書けなければ IOException。
    /// 入力のスレッドからは呼ばない (ファイルを読み書きする)。
    /// </summary>
    public static Result Sync(string dataDirectory, string syncDirectory, string appVersion)
    {
        Directory.CreateDirectory(syncDirectory);
        var id = DeviceId(dataDirectory);
        var changed = new List<string>();
        var devices = 0;
        foreach (var file in Directory.EnumerateFiles(syncDirectory, "*" + Extension))
        {
            if (string.Equals(Path.GetFileNameWithoutExtension(file), id, StringComparison.OrdinalIgnoreCase)) continue;
            BackupContents backup;
            try
            {
                if (new FileInfo(file).Length > DataMerge.MaxFileLength) continue;
                backup = Backup.Read(File.ReadAllBytes(file));
            }
            catch (Exception ex) when (DataFile.IsFileError(ex) || ex is InvalidDataException)
            {
                // クラウドの同期の途中で、まだ全部届いていないファイルかもしれない。次の同期で読み直す
                Diagnostics.Log.Warn($"同期フォルダーの {Path.GetFileName(file)} を読めないので、飛ばします: {ex.Message}");
                continue;
            }
            devices++;
            foreach (var name in DataMerge.MergeInto(dataDirectory, backup.Files))
            {
                if (!changed.Contains(name)) changed.Add(name);
            }
        }
        WriteOwn(dataDirectory, Path.Combine(syncDirectory, id + Extension), appVersion);
        if (changed.Count > 0) Diagnostics.Log.Info($"同期フォルダーから、{string.Join("・", changed)} に合体しました。");
        return new Result(devices, changed);
    }

    /// <summary>この PC のファイルを書く。中身 (合体するファイル) が前に書いたものと同じなら、書かない (クラウドに毎回転送させない)。</summary>
    private static void WriteOwn(string dataDirectory, string path, string appVersion)
    {
        var (content, _) = Backup.Create(dataDirectory, appVersion, DataMerge.IsMergeable);
        if (File.Exists(path) && SameFiles(File.ReadAllBytes(path), content)) return;
        DataFile.Write(path, temp => File.WriteAllBytes(temp, content));
    }

    private static bool SameFiles(byte[] previous, byte[] current)
    {
        try
        {
            var before = Backup.Read(previous).Files.OrderBy(f => f.Name, StringComparer.Ordinal).ToList();
            var after = Backup.Read(current).Files.OrderBy(f => f.Name, StringComparer.Ordinal).ToList();
            return before.Count == after.Count && before.Zip(after).All(pair => pair.First.Name == pair.Second.Name && pair.First.Bytes.AsSpan().SequenceEqual(pair.Second.Bytes));
        }
        catch (InvalidDataException)
        {
            return false;
        }
    }

    /// <summary>この PC の ID。データフォルダーに無ければ作る (英数字 32 文字)。</summary>
    internal static string DeviceId(string dataDirectory)
    {
        var path = Path.Combine(dataDirectory, DeviceIdFileName);
        try
        {
            if (File.Exists(path) && File.ReadAllText(path).Trim() is var saved && Regex.IsMatch(saved, "^[0-9a-f]{32}$")) return saved;
        }
        catch (Exception ex) when (DataFile.IsFileError(ex))
        {
            // 読めなければ、新しい ID を作る (書けなければ IOException)
            Diagnostics.Log.Warn($"{DeviceIdFileName} を読めません: {ex.Message}");
        }
        var id = Guid.NewGuid().ToString("N");
        DataFile.Write(path, temp => File.WriteAllText(temp, id));
        return id;
    }
}
