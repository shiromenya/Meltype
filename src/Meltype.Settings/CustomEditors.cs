// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Meltype.Config;

namespace Meltype.SettingsApp;

/// <summary>種類だけでは部品が決まらない項目の部品 (<see cref="SettingEditors"/> に項目名で登録する)。</summary>
internal static class CustomEditors
{
    /// <summary>OFF から ON にするときだけ確かめる。キャンセルなら OFF に戻す。</summary>
    public static Editor UpdatePrerelease(EditorContext context)
    {
        ToggleSwitch? toggle = null;
        toggle = SettingEditors.Switch((bool)context.Value!, async on =>
        {
            if (on && !await Dialogs.Ask(context.Owner, "プレリリース版の自動更新",
                    "プレリリース版は、正式版の前に試してもらうための版です。不具合や動作の不安定さが含まれることがあります。\n\n" +
                    "プレリリース版も自動で更新するようにしますか？ (あとから OFF に戻せます)", ok: "有効にする"))
            {
                toggle!.IsChecked = false;
                return;
            }
            context.Set(on);
        });
        return new Editor(toggle);
    }

    private const string DefaultFont = "既定";

    /// <summary>この PC のフォントから選ぶ。今は無いフォントを選んでいたら、選んだままにする。</summary>
    public static Editor Font(EditorContext context)
    {
        var current = (string?)context.Value ?? "";
        var names = FontManager.Current.SystemFonts.Select(f => f.Name).Order(StringComparer.CurrentCulture).ToList();
        if (current.Length > 0 && !names.Contains(current)) names.Insert(0, current);
        names.Insert(0, DefaultFont);
        var combo = new ComboBox { ItemsSource = names, SelectedItem = current.Length == 0 ? DefaultFont : current, MinWidth = 200, MaxDropDownHeight = 400 };
        combo.SelectionChanged += (_, _) =>
        {
            if (combo.SelectedItem is string name) context.Set(name == DefaultFont ? "" : name);
        };
        return new Editor(combo);
    }

    /// <summary>
    /// #RRGGBB の色。横に今の色の見本を出す。空なら既定の色 (項目の説明に書いてある)。
    /// customTheme の色 (変換ボックスのカスタムの色) は「変換ボックスの色」がカスタムのときだけ使うので、色を決めたらカスタムにする。
    /// </summary>
    public static Editor Color(EditorContext context, bool customTheme = false)
    {
        var swatch = new Border { Width = 28, Height = 28, CornerRadius = new(4), BorderThickness = new(1), BorderBrush = Brushes.Gray };
        var warning = new TextBlock { Foreground = Brushes.OrangeRed, TextWrapping = TextWrapping.Wrap, MaxWidth = 320 };
        void Show(string text)
        {
            swatch.Background = Avalonia.Media.Color.TryParse(text, out var color) ? new SolidColorBrush(color) : null;
            // 読みにくい組み合わせは止めずに知らせる (保存するかは利用者が決める)
            warning.Text = customTheme ? context.Store.Current.ColorWarning() ?? "" : "";
            warning.IsVisible = warning.Text.Length > 0;
        }
        var box = SettingEditors.Text((string?)context.Value ?? "", text =>
        {
            if (customTheme)
            {
                // 「変換ボックスの色」も変わるので、ページを出し直す
                context.Edit(settings =>
                {
                    context.Item.Property.SetValue(settings, text.Trim());
                    settings.CompositionTheme = CompositionTheme.Custom;
                }, showAll: true);
                return;
            }
            context.Set(text.Trim());
            Show(text.Trim());
        });
        box.MinWidth = 120;
        box.PlaceholderText = "既定";
        Show(box.Text ?? "");
        return new Editor(new StackPanel
        {
            Spacing = 4,
            HorizontalAlignment = HorizontalAlignment.Right,
            Children =
            {
                new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { swatch, box } },
                warning,
            },
        });
    }

    private const string AutoSymbol = "自動";

    /// <summary>
    /// 設定「記号の形」(<see cref="Settings.Symbols"/>): 打った記号ごとに、自動か選べる形 (<see cref="SymbolRow.Forms"/>) のどれかを選ぶ。
    /// 対になる記号は開きと閉じを 1 つで選ぶ。自動を選んだ記号は設定の値から消す。
    /// </summary>
    public static Editor Symbols(EditorContext context)
    {
        var symbols = new Dictionary<string, string>((Dictionary<string, string>)context.Value!);
        var cells = new WrapPanel { Orientation = Orientation.Horizontal };
        foreach (var row in SymbolRow.All)
        {
            List<string?> forms = [null, .. row.Forms];
            var choice = new ComboBox
            {
                ItemsSource = forms.Select(f => f is null ? AutoSymbol : string.Join(" ", f.ToCharArray())).ToList(),
                SelectedIndex = forms.IndexOf(symbols.GetValueOrDefault(row.Typed)),
                MinWidth = 96,
                VerticalAlignment = VerticalAlignment.Center,
            };
            var label = string.Join(" ", row.Typed.ToCharArray());
            Avalonia.Automation.AutomationProperties.SetName(choice, label);
            choice.SelectionChanged += (_, _) =>
            {
                if (choice.SelectedIndex < 0) return;
                if (forms[choice.SelectedIndex] is { } form) symbols[row.Typed] = form;
                else symbols.Remove(row.Typed);
                context.Set(new Dictionary<string, string>(symbols));
            };
            cells.Children.Add(new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 8,
                Margin = new Avalonia.Thickness(0, 0, 24, 6),
                Children =
                {
                    new TextBlock { Text = label, Width = 32, FontFamily = new FontFamily("monospace"), VerticalAlignment = VerticalAlignment.Center },
                    choice,
                },
            });
        }
        return new Editor(cells, Wide: true);
    }

    private const int MaxBackgroundImageEdge = 640;

    /// <summary>
    /// 変換ボックスの背景画像: PNG/JPEG/WebP を選んで長辺 640px 以下に縮小し、
    /// データフォルダーに composition-bg.png として保存する。ファイルはロックしない。
    /// </summary>
    public static Editor BackgroundImage(EditorContext context)
    {
        var previewImage = new Image { Stretch = Stretch.UniformToFill };
        var placeholder = new TextBlock
        {
            Text = "未設定",
            FontSize = 11,
            Foreground = Brushes.Gray,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        };
        var preview = new Border
        {
            Width = 96,
            Height = 54,
            CornerRadius = new(4),
            ClipToBounds = true,
            BorderThickness = new(1),
            BorderBrush = Brushes.Gray,
            Child = new Grid { Children = { placeholder, previewImage } },
        };
        var choose = new Button { Content = "画像を選ぶ…" };
        var clear = new Button { Content = "クリア" };
        var message = Pages.Message();
        Bitmap? loaded = null;

        void SetBitmap(Bitmap? next)
        {
            var previous = loaded;
            loaded = next;
            previewImage.Source = next;
            placeholder.IsVisible = next is null;
            previous?.Dispose();
        }

        void Refresh(string? fileName)
        {
            var path = AppPaths.ResolveCompositionBackgroundPath(fileName);
            clear.IsEnabled = !string.IsNullOrEmpty(fileName);
            if (path is null || !File.Exists(path))
            {
                SetBitmap(null);
                return;
            }
            try
            {
                using var stream = new MemoryStream(File.ReadAllBytes(path));
                SetBitmap(new Bitmap(stream));
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException or InvalidOperationException)
            {
                SetBitmap(null);
                Pages.Show(message, $"画像を読み込めませんでした: {ex.Message}", error: true);
            }
        }

        choose.Click += async (_, _) =>
        {
            Pages.Show(message, "");
            try
            {
                var bytes = await Pages.OpenFile(context.Owner, "変換ボックスの背景画像を選ぶ", "画像", ["*.png", "*.jpg", "*.jpeg", "*.webp"]);
                if (bytes is null) return;
                SaveScaledBackgroundImage(bytes, AppPaths.CompositionBackgroundFile);
                context.Set(AppPaths.CompositionBackgroundFileName);
                Refresh(AppPaths.CompositionBackgroundFileName);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException or InvalidOperationException)
            {
                Pages.Show(message, $"画像を保存できませんでした: {ex.Message}", error: true);
            }
        };

        clear.Click += (_, _) =>
        {
            Pages.Show(message, "");
            try
            {
                if (File.Exists(AppPaths.CompositionBackgroundFile)) File.Delete(AppPaths.CompositionBackgroundFile);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                // ファイルが消せなくても設定は OFF に戻す
                Pages.Show(message, $"画像ファイルを削除できませんでした: {ex.Message}", error: true);
            }
            context.Set("");
            Refresh("");
        };

        Refresh((string?)context.Value);

        var panel = new StackPanel
        {
            Spacing = 4,
            HorizontalAlignment = HorizontalAlignment.Right,
            Children =
            {
                new StackPanel
                {
                    Orientation = Orientation.Horizontal,
                    Spacing = 8,
                    VerticalAlignment = VerticalAlignment.Center,
                    Children = { preview, choose, clear },
                },
                message,
            },
        };
        panel.DetachedFromVisualTree += (_, _) => SetBitmap(null);
        return new Editor(panel);
    }

    private static void SaveScaledBackgroundImage(byte[] bytes, string destination)
    {
        using var input = new MemoryStream(bytes);
        using var source = new Bitmap(input);
        var (w, h) = (source.PixelSize.Width, source.PixelSize.Height);
        if (w <= 0 || h <= 0) throw new InvalidOperationException("画像の大きさが不正です。");
        var maxEdge = Math.Max(w, h);
        Bitmap? scaled = null;
        try
        {
            var output = source;
            if (maxEdge > MaxBackgroundImageEdge)
            {
                var ratio = (double)MaxBackgroundImageEdge / maxEdge;
                var targetWidth = Math.Max(1, (int)Math.Round(w * ratio));
                var targetHeight = Math.Max(1, (int)Math.Round(h * ratio));
                scaled = source.CreateScaledBitmap(new PixelSize(targetWidth, targetHeight), BitmapInterpolationMode.HighQuality);
                output = scaled;
            }
            if (Path.GetDirectoryName(destination) is { Length: > 0 } dir) Directory.CreateDirectory(dir);
            var temp = destination + ".tmp";
            output.Save(temp, PngBitmapEncoderOptions.Default);
            File.Move(temp, destination, overwrite: true);
        }
        finally
        {
            scaled?.Dispose();
        }
    }

    /// <summary>背景画像の上に重ねるテーマ背景色の濃さ (20〜90%、5% 刻み)。</summary>
    public static Editor BackgroundDim(EditorContext context)
    {
        var current = Math.Clamp((int)(context.Value ?? Settings.DefaultCompositionBackgroundDim),
            Settings.CompositionBackgroundDimMin, Settings.CompositionBackgroundDimMax);
        var label = new TextBlock { Text = $"{current}%", Width = 42, VerticalAlignment = VerticalAlignment.Center };
        var slider = new Slider
        {
            Minimum = Settings.CompositionBackgroundDimMin,
            Maximum = Settings.CompositionBackgroundDimMax,
            Value = current,
            TickFrequency = 5,
            IsSnapToTickEnabled = true,
            Width = 150,
            VerticalAlignment = VerticalAlignment.Center,
        };
        var saved = current;
        slider.PropertyChanged += (_, e) =>
        {
            if (e.Property != Slider.ValueProperty) return;
            var value = Math.Clamp((int)Math.Round(slider.Value), Settings.CompositionBackgroundDimMin, Settings.CompositionBackgroundDimMax);
            label.Text = $"{value}%";
            if (value == saved) return;
            saved = value;
            context.Set(value);
        };
        return new Editor(new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            VerticalAlignment = VerticalAlignment.Center,
            Children = { slider, label },
        });
    }
}
