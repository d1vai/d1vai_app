using D1V.Core.Protocol;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.System;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Storage.Streams;

namespace D1V.Workbench.Common;

internal static class ModelBrowser
{
    private sealed record Entry(LocalModelProvider Provider, LocalModelInfo Model, string Label)
    {
        public override string ToString() => Label;
    }

    private static object ChannelLabel(LocalModelProvider provider)
    {
        if (provider.IsPai)
        {
            var logo = new Image { Width = 17, Height = 17 };
            logo.Loaded += (_, _) => _ = LoadBrand(logo);
            return new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8,
                Children = { logo, new TextBlock { Text = "D1V · PAI" } } };
        }
        var asset = provider.Id switch
        {
            "agent:codex" => "openai",
            "agent:claude" => "claude",
            "agent:copilot" => "githubcopilot",
            "agent:opencode" => "opencode",
            "agent:codebuddy" => "codebuddy",
            _ => null
        };
        if (asset == null) return provider.DisplayName;
        var image = new Image { Width = 17, Height = 17 };
        image.Loaded += (_, _) => _ = LoadIcon(image, asset);
        image.ActualThemeChanged += (_, _) => _ = LoadIcon(image, asset);
        return new StackPanel
        {
            Orientation = Orientation.Horizontal, Spacing = 8,
            Children = { image, new TextBlock { Text = provider.DisplayName } }
        };
    }

    private static async Task LoadBrand(Image image)
    {
        try
        {
            using var resource = typeof(ModelBrowser).Assembly.GetManifestResourceStream("D1V.ProviderIcons.BrandLogo.png");
            if (resource == null) return;
            using var stream = new InMemoryRandomAccessStream();
            using (var writer = new DataWriter(stream.GetOutputStreamAt(0)))
            {
                using var buffer = new MemoryStream();
                await resource.CopyToAsync(buffer);
                writer.WriteBytes(buffer.ToArray());
                await writer.StoreAsync();
                writer.DetachStream();
            }
            stream.Seek(0);
            var bitmap = new BitmapImage { DecodePixelWidth = 48 };
            await bitmap.SetSourceAsync(stream);
            image.Source = bitmap;
        }
        catch (Exception) { }
    }

    private static async Task LoadIcon(Image image, string asset)
    {
        try
        {
            var theme = image.ActualTheme;
            var tint = asset switch
            {
                "claude" => "#D9734D",
                "codebuddy" => "#4285F4",
                _ => theme == ElementTheme.Dark ? "#F0F0F0" : "#222222"
            };
            using var resource = typeof(ModelBrowser).Assembly.GetManifestResourceStream($"D1V.ProviderIcons.Provider-{asset}.svg");
            if (resource == null) return;
            using var reader = new StreamReader(resource);
            using var stream = new InMemoryRandomAccessStream();
            using (var writer = new DataWriter(stream.GetOutputStreamAt(0)))
            {
                writer.WriteString(reader.ReadToEnd().Replace("#000000", tint));
                await writer.StoreAsync();
                writer.DetachStream();
            }
            stream.Seek(0);
            var icon = new SvgImageSource { RasterizePixelWidth = 48 };
            if (await icon.SetSourceAsync(stream) == SvgImageSourceLoadStatus.Success && image.ActualTheme == theme)
                image.Source = icon;
        }
        catch (Exception) { /* The provider name remains usable without artwork. */ }
    }

    public static Flyout Create(LocalModelsListResult catalog, string? providerId, string? modelId,
        Action<LocalModelInfo, LocalModelProvider> pick, string? hostedNote = null)
    {
        var flyout = new Flyout();
        var search = new TextBox { PlaceholderText = ViewStrings.T("ModelSearch") };
        var channel = new ComboBox { HorizontalAlignment = HorizontalAlignment.Stretch };
        channel.Items.Add(ViewStrings.T("AllModels"));
        var entries = new List<Entry>();
        foreach (var p in catalog.Providers)
        {
            channel.Items.Add(ChannelLabel(p));
            if (!p.Available) continue;
            foreach (var m in p.Models)
            {
                var mark = p.Id == providerId && m.Id == modelId ? "✓  " : "";
                entries.Add(new(p, m, $"{mark}{m.DisplayName}   ·   {(p.IsPai ? "D1V · PAI" : p.DisplayName)}"));
            }
        }
        channel.SelectedIndex = 0;
        var list = new ListView { Height = 286, IsItemClickEnabled = true };
        var note = new TextBlock { TextWrapping = TextWrapping.Wrap, Opacity = 0.75 };
        flyout.Content = new StackPanel { Width = 354, Spacing = 8, Children = { search, channel, list, note } };

        void Refresh()
        {
            var selected = channel.SelectedIndex > 0 ? catalog.Providers[channel.SelectedIndex - 1] : null;
            var terms = search.Text.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
            var rows = entries.Where(e => (selected == null || ReferenceEquals(selected, e.Provider))
                && terms.All(t => e.Label.Contains(t, StringComparison.OrdinalIgnoreCase)
                    || e.Model.Id.Contains(t, StringComparison.OrdinalIgnoreCase)
                    || e.Provider.Id?.Contains(t, StringComparison.OrdinalIgnoreCase) == true)).ToArray();
            list.ItemsSource = rows;
            list.SelectedItem = rows.FirstOrDefault(e => e.Provider.Id == providerId && e.Model.Id == modelId) ?? rows.FirstOrDefault();
            if (list.SelectedItem != null) list.ScrollIntoView(list.SelectedItem);
            note.Text = selected is { Available: false } ? (selected.IsPai ? hostedNote : null) ?? selected.Reason ?? ViewStrings.T("ModelsEmpty")
                : rows.Length == 0 ? ViewStrings.T("ModelsEmpty") : selected == null ? hostedNote ?? "" : "";
            note.Visibility = note.Text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        }

        void Choose(Entry item)
        {
            flyout.Hide();
            pick(item.Model, item.Provider);
        }
        list.ItemClick += (_, e) => { if (e.ClickedItem is Entry entry) Choose(entry); };
        search.TextChanged += (_, _) => Refresh();
        channel.SelectionChanged += (_, _) => Refresh();
        search.PreviewKeyDown += (_, e) =>
        {
            if (e.Key == VirtualKey.Enter && list.SelectedItem is Entry entry) Choose(entry);
            else if (e.Key is VirtualKey.Up or VirtualKey.Down && list.Items.Count > 0)
            {
                list.SelectedIndex = Math.Clamp(list.SelectedIndex + (e.Key == VirtualKey.Up ? -1 : 1), 0, list.Items.Count - 1);
                list.ScrollIntoView(list.SelectedItem);
            }
            else return;
            e.Handled = true;
        };
        flyout.Opened += (_, _) => { search.Text = ""; channel.SelectedIndex = 0; Refresh(); search.Focus(FocusState.Programmatic); };
        return flyout;
    }
}
