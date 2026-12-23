using D1V.Core.Agents;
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
        if (provider.Kind != LocalProviderKind.Agent || provider.Id is not { } id) return provider.DisplayName;
        return new StackPanel
        {
            Orientation = Orientation.Horizontal, Spacing = 8,
            Children = { AgentIcon.Create(id["agent:".Length..], 17), new TextBlock { Text = provider.DisplayName } }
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

    public static Flyout Create(LocalModelsListResult catalog, string? providerId, string? modelId,
        Action<LocalModelInfo, LocalModelProvider> pick, string? hostedNote = null, AgentUsageCenter? agents = null)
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
                var free = m.Free ? $"{ViewStrings.T("Free")}   ·   " : "";
                entries.Add(new(p, m, $"{mark}{m.DisplayName}   ·   {free}{(p.IsPai ? "D1V · PAI" : p.DisplayName)}"));
            }
        }
        channel.SelectedIndex = 0;
        var list = new ListView { Height = 286, IsItemClickEnabled = true };
        var note = new TextBlock { TextWrapping = TextWrapping.Wrap, Opacity = 0.75 };
        var signIn = new StackPanel { Height = 286, Spacing = 10, VerticalAlignment = VerticalAlignment.Center, Visibility = Visibility.Collapsed };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(channel, ViewStrings.T("ModelChannel"));
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(list, ViewStrings.T("NewSession_Model"));
        flyout.Content = new StackPanel { Width = 354, Spacing = 8, Children = { search, channel, list, signIn, note } };
        // Agents whose models the user wants to see all the same.
        var shown = new HashSet<string>(StringComparer.Ordinal);
        LocalAgentUsage.Provider? SignedOut(LocalModelProvider provider) =>
            agents is null || provider.Id is null || shown.Contains(provider.Id) ? null : LocalAgentUsage.SignedOut(provider, agents.Providers);

        void Refresh()
        {
            var selected = channel.SelectedIndex > 0 ? catalog.Providers[channel.SelectedIndex - 1] : null;
            var terms = search.Text.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
            var rows = entries.Where(e => (selected == null || ReferenceEquals(selected, e.Provider))
                && SignedOut(e.Provider) == null
                && terms.All(t => e.Label.Contains(t, StringComparison.OrdinalIgnoreCase)
                    || e.Model.Id.Contains(t, StringComparison.OrdinalIgnoreCase)
                    || e.Provider.Id?.Contains(t, StringComparison.OrdinalIgnoreCase) == true)).ToArray();
            list.ItemsSource = rows;
            list.SelectedItem = rows.FirstOrDefault(e => e.Provider.Id == providerId && e.Model.Id == modelId) ?? rows.FirstOrDefault();
            if (list.SelectedItem != null) list.ScrollIntoView(list.SelectedItem);
            note.Text = selected is { Available: false } ? (selected.IsPai ? hostedNote : null) ?? selected.Reason ?? ViewStrings.T("ModelsEmpty")
                : rows.Length == 0 ? ViewStrings.T("ModelsEmpty") : selected == null ? hostedNote ?? "" : "";
            var pending = selected is null ? null : SignedOut(selected);
            if (pending is not null) note.Text = "";
            note.Visibility = note.Text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
            list.Visibility = pending is null ? Visibility.Visible : Visibility.Collapsed;
            signIn.Visibility = pending is null ? Visibility.Collapsed : Visibility.Visible;
            signIn.Children.Clear();
            if (pending is not null) Prompt(pending, selected!);
        }

        // In place of models that could not be used.
        void Prompt(LocalAgentUsage.Provider agent, LocalModelProvider provider)
        {
            var mark = AgentIcon.Create(agent.Id, 30);
            mark.HorizontalAlignment = HorizontalAlignment.Center;
            mark.Margin = new Thickness(0, 60, 0, 0);
            signIn.Children.Add(mark);
            signIn.Children.Add(Centered(ViewStrings.TF("Agent_SignInToUse", agent.Name), 1));
            signIn.Children.Add(Centered(ViewStrings.T("Agent_ModelsAfter"), 0.7));
            if (AgentLogins.Parse(agent.Id) is { } login)
            {
                var button = new Button { Content = AgentText.SignInTitle(agent), HorizontalAlignment = HorizontalAlignment.Center };
                if (Application.Current?.Resources.TryGetValue("AccentButtonStyle", out var style) == true) button.Style = (Style)style;
                button.Click += (_, _) => { flyout.Hide(); agents!.SignInFromElsewhere(login, installing: !agent.IsInstalled); };
                signIn.Children.Add(button);
            }
            // It may have a key D1V does not know about.
            var anyway = new HyperlinkButton { Content = ViewStrings.T("Agent_ShowModels"), HorizontalAlignment = HorizontalAlignment.Center };
            anyway.Click += (_, _) => { shown.Add(provider.Id!); Refresh(); };
            signIn.Children.Add(anyway);
        }

        static TextBlock Centered(string text, double opacity) =>
            new() { Text = text, Opacity = opacity, TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center };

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
        Action changed = () => Refresh();
        flyout.Opened += (_, _) =>
        {
            search.Text = "";
            // The session's own agent is signed out: that comes first.
            var current = catalog.Providers.ToList().FindIndex(pr => pr.Id == providerId);
            channel.SelectedIndex = current >= 0 && SignedOut(catalog.Providers[current]) != null ? current + 1 : 0;
            Refresh();
            search.Focus(FocusState.Programmatic);
            if (agents is null) return;
            agents.Changed += changed;
            _ = agents.RefreshIfOlderAsync(TimeSpan.FromSeconds(10));
        };
        flyout.Closed += (_, _) => { if (agents is not null) agents.Changed -= changed; };
        return flyout;
    }
}
