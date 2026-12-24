using D1V.Controls.Theme;
using D1V.Core.Agents;
using D1V.Core.Protocol;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Storage.Streams;
using Windows.System;

namespace D1V.Workbench.Common;

/// <summary>
/// The model picker (ModelBrowser in SessionOptionMenus.swift): a search field with the result
/// count, providers on the left, models on the right. The rules are <see cref="ModelPickerState"/>'s.
/// </summary>
internal static class ModelBrowser
{
    private sealed record Row(int Index, string Name, string? Provider, bool Free, bool Current, bool Active, bool Enabled, string Tip);

    /// <param name="catalog">Null while the catalogue is not there.</param>
    /// <param name="isOnline">Offline, D1V's own models cannot answer.</param>
    public static Flyout Create(LocalModelsListResult? catalog, string? providerId, string? modelId,
        Action<LocalModelInfo, LocalModelProvider> pick, string? hostedNote = null, AgentUsageCenter? agents = null, bool isOnline = true,
        Action? addProvider = null, Func<Task<LocalModelsListResult?>>? load = null)
    {
        addProvider ??= agents?.ShowSettings;
        var failed = false;
        var loading = false;
        var flyout = new Flyout();
        var presenter = new Style(typeof(FlyoutPresenter));
        if (Application.Current?.Resources.TryGetValue("DefaultFlyoutPresenterStyle", out var basis) == true && basis is Style basedOn)
            presenter.BasedOn = basedOn;
        presenter.Setters.Add(new Setter(Control.PaddingProperty, new Thickness(0)));
        presenter.Setters.Add(new Setter(FrameworkElement.MinWidthProperty, 0d));
        presenter.Setters.Add(new Setter(FrameworkElement.MaxWidthProperty, ModelPickerPlacement.Width + 4));
        presenter.Setters.Add(new Setter(FrameworkElement.MaxHeightProperty, ModelPickerPlacement.ListHeight + ModelPickerPlacement.Chrome + 40));
        presenter.Setters.Add(new Setter(Control.CornerRadiusProperty, new CornerRadius(8)));
        presenter.Setters.Add(new Setter(ScrollViewer.VerticalScrollBarVisibilityProperty, ScrollBarVisibility.Disabled));
        presenter.Setters.Add(new Setter(ScrollViewer.VerticalScrollModeProperty, ScrollMode.Disabled));
        flyout.FlyoutPresenterStyle = presenter;

        LocalAgentUsage.Provider? Agent(LocalModelProvider provider) =>
            agents is null || provider.Id is null ? null : LocalAgentUsage.SignedOut(provider, agents.Providers);

        View? view = null;
        Action changed = () => view?.Refresh();
        void Build()
        {
            var anchor = flyout.Target;
            var theme = anchor?.ActualTheme ?? Ui.Theme;
            var window = anchor?.XamlRoot?.Size ?? new Windows.Foundation.Size(1200, 800);
            var top = anchor is null ? window.Height : anchor.TransformToVisual(null).TransformPoint(default).Y;
            var place = ModelPickerPlacement.Place(window.Width, window.Height, top, top + (anchor?.ActualHeight ?? 0));
            // Beside the button, on the side with room: never over the title bar.
            flyout.Placement = place.Above ? FlyoutPlacementMode.TopEdgeAlignedRight : FlyoutPlacementMode.BottomEdgeAlignedRight;
            var state = new ModelPickerState(catalog, providerId, modelId, isOnline, p => Agent(p) is not null, failed || load is null);
            view = new View(flyout, state, D1VPalette.For(theme), place, Agent, agents, pick, hostedNote, addProvider,
                load is null ? null : () => _ = Load());
            view.Root.RequestedTheme = theme;
            flyout.Content = view.Root;
        }

        // Opened before the catalogue arrived: read it here, and offer Retry when that fails.
        async Task Load()
        {
            if (load is null || loading || catalog is not null) return;
            loading = true;
            if (failed)
            {
                failed = false;
                Build();
            }
            try { catalog = await load(); }
            catch (Exception) { catalog = null; }
            loading = false;
            failed = catalog is null;
            if (view is null) return;
            Build();
            view.Opened();
        }

        flyout.Opening += (_, _) => Build();
        flyout.Opened += (_, _) =>
        {
            view?.Opened();
            if (catalog is null) _ = Load();
            if (agents is null) return;
            agents.Changed += changed;
            _ = agents.RefreshIfOlderAsync(TimeSpan.FromSeconds(10));
        };
        flyout.Closed += (_, _) =>
        {
            if (agents is not null) agents.Changed -= changed;
            // Nothing of a closed picker is kept.
            flyout.Content = null;
            view = null;
        };
        return flyout;
    }

    private static string ProviderName(LocalModelProvider provider) => provider.IsPai ? "D1V · PAI" : provider.DisplayName;

    private sealed class View
    {
        private readonly Flyout _flyout;
        private readonly ModelPickerState _state;
        private readonly D1VPalette _p;
        private readonly Func<LocalModelProvider, LocalAgentUsage.Provider?> _agent;
        private readonly AgentUsageCenter? _agents;
        private readonly Action<LocalModelInfo, LocalModelProvider> _pick;
        private readonly string? _hostedNote;
        private readonly Action? _retry;
        private readonly TextBox _search;
        private readonly TextBlock _count;
        private readonly StackPanel _providers = new() { Spacing = 2, Padding = new Thickness(4) };
        private readonly List<Button> _providerButtons = [];
        private readonly VirtualList _list;
        private readonly Grid _message = new() { Padding = new Thickness(16) };
        private readonly TextBlock _banner;
        private readonly TextBlock _note;
        private bool _composing;
        private int _announced = -1;
        private string _shown = "";

        public Grid Root { get; }

        public View(Flyout flyout, ModelPickerState state, D1VPalette p, ModelPickerPlacement.Result place,
            Func<LocalModelProvider, LocalAgentUsage.Provider?> agent, AgentUsageCenter? agents,
            Action<LocalModelInfo, LocalModelProvider> pick, string? hostedNote, Action? addProvider, Action? retry)
        {
            (_flyout, _state, _p, _agent, _agents, _pick, _hostedNote) = (flyout, state, p, agent, agents, pick, hostedNote);
            _retry = retry;

            _search = new TextBox
            {
                PlaceholderText = ViewStrings.T("ModelSearch"), BorderThickness = new Thickness(0),
                VerticalAlignment = VerticalAlignment.Center,
            };
            D1V.Controls.UI.SingleLinePlaceholder(_search);
            // One search row across the top, as on the Mac: no box of its own inside it.
            _search.Background = p.Transparent;
            _search.Resources["TextControlBorderThemeThicknessFocused"] = new Thickness(0);
            foreach (var key in new[] { "TextControlBackgroundPointerOver", "TextControlBackgroundFocused", "TextControlBorderBrushPointerOver", "TextControlBorderBrushFocused" })
                _search.Resources[key] = p.Transparent;
            AutomationProperties.SetName(_search, ViewStrings.T("ModelSearch"));
            _count = Ui.Text("", D1VTypography.Caption, p.TertiaryText);
            var searchRow = Ui.Columns("Auto,*,Auto", 8, Ui.Icon(Glyph.Search, 14, p.SecondaryText), _search, _count);
            searchRow.Padding = new Thickness(12, 6, 12, 6);

            _list = new VirtualList(r => ((Row)r).Provider is null ? "one" : "two", kind => RowElement(kind == "two"), Bind, r => ((Row)r).Index.ToString(), 2);
            _list.Padding = new Thickness(4);
            AutomationProperties.SetName(_list, ViewStrings.T("NewSession_Model"));
            _banner = Ui.Text("", D1VTypography.Caption, p.SecondaryText, wrap: true);
            _banner.Margin = new Thickness(12, 6, 12, 2);
            var right = Ui.Rows("Auto,*", _banner, null);
            Grid.SetRow(_list, 1);
            Grid.SetRow(_message, 1);
            right.Children.Add(_list);
            right.Children.Add(_message);

            var left = new ScrollViewer { Content = _providers, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
            AutomationProperties.SetName(left, ViewStrings.T("ModelChannel"));
            var body = new Grid { Height = place.ListHeight };
            body.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(place.ProviderWidth) });
            body.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            body.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var divider = Ui.Divider(p, vertical: true);
            Grid.SetColumn(divider, 1);
            Grid.SetColumn(right, 2);
            body.Children.Add(left);
            body.Children.Add(divider);
            body.Children.Add(right);

            _note = Ui.Text("", D1VTypography.Caption, p.SecondaryText, wrap: true);
            UIElement? add = null;
            if (addProvider is { } settings)
            {
                var link = new HyperlinkButton { Content = ViewStrings.T("ModelAddProvider"), Padding = new Thickness(8, 4, 8, 4), FontSize = D1VTypography.Caption };
                link.Click += (_, _) => { _flyout.Hide(); settings(); };
                add = link;
            }
            var footer = Ui.Columns("*,Auto", 8, _note, add);
            footer.Padding = new Thickness(12, 4, 4, 4);
            footer.MinHeight = 40;

            Root = Ui.Rows("Auto,Auto,Auto,Auto,Auto", searchRow, Ui.Divider(p), body, Ui.Divider(p), footer);
            Root.Width = place.Width;

            _search.TextCompositionStarted += (_, _) => _composing = true;
            _search.TextCompositionEnded += (_, _) => _composing = false;
            _search.TextChanged += (_, _) => { _state.SetQuery(_search.Text); Show(); };
            _search.PreviewKeyDown += OnKey;
            BuildProviders();
            Show();
        }

        public void Opened()
        {
            _search.Focus(FocusState.Programmatic);
            Reveal();
        }

        private void OnKey(object sender, Microsoft.UI.Xaml.Input.KeyRoutedEventArgs e)
        {
            // Keys an input method is composing with stay with it.
            if (_composing || e.OriginalKey == (VirtualKey)229) return;
            if (e.Key == VirtualKey.Escape)
            {
                e.Handled = true;
                _flyout.Hide();
                return;
            }
            ModelPickerKey? key = e.Key switch
            {
                VirtualKey.Up => ModelPickerKey.Up,
                VirtualKey.Down => ModelPickerKey.Down,
                VirtualKey.Left => ModelPickerKey.Left,
                VirtualKey.Right => ModelPickerKey.Right,
                VirtualKey.Enter => ModelPickerKey.Enter,
                _ => null,
            };
            if (key is not { } k) return;
            var result = _state.Key(k, _search.SelectionStart == 0 && _search.SelectionLength == 0, _search.SelectionStart >= _search.Text.Length);
            if (result == ModelPickerKeyResult.PassThrough) return;
            e.Handled = true;
            if (result == ModelPickerKeyResult.Pick && _state.Selected is { } entry) Choose(entry);
            else
            {
                Show();
                Reveal();
            }
        }

        private void Choose(ModelPickerEntry entry)
        {
            _flyout.Hide();
            _pick(entry.Model, entry.Provider);
        }

        public void Refresh()
        {
            // A sign-in that ended while the picker is open changes which models there are.
            _state.Reload();
            Show();
        }

        private void Show()
        {
            for (var i = 0; i < _providerButtons.Count; i++)
            {
                var index = i - 1;
                var selected = (_state.Scope ?? -1) == index;
                var button = _providerButtons[i];
                button.Background = selected ? _p.Selected : _p.Transparent;
                if (_p.IsHighContrast && button.Content is Grid texts)
                    ((TextBlock)texts.Children[1]).Foreground = selected ? _p.OnAccent : _p.Text;
                button.BorderBrush = selected && _state.Column == ModelPickerColumn.Providers ? _p.Accent : _p.Transparent;
                AutomationProperties.SetItemStatus(button, selected ? "selected" : "");
                if (index >= 0 && button.Content is Grid grid && grid.Children.Count > 2)
                    grid.Children[2].Visibility = _state.SignedOut(_state.Providers[index]) ? Visibility.Visible : Visibility.Collapsed;
            }
            var pane = _state.Pane;
            var scope = _state.ScopeProvider;
            _count.Text = pane == ModelPickerPane.Models ? _state.Results.Count.ToString() : "";
            AutomationProperties.SetName(_count, ViewStrings.TF("ModelCount", _state.Results.Count));
            _banner.Text = pane != ModelPickerPane.Models || scope is null ? ""
                : _state.Unreachable(scope) ? ViewStrings.T("ModelNeedsInternet")
                : !scope.Available ? scope.Reason ?? ViewStrings.T("ModelUnavailable")
                : scope.UsesAccountDefault ? ViewStrings.T("ModelAccountDefault") : "";
            _banner.Visibility = _banner.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
            _note.Text = scope is null || scope.IsPai ? _hostedNote ?? "" : "";

            _list.Visibility = pane == ModelPickerPane.Models ? Visibility.Visible : Visibility.Collapsed;
            _message.Visibility = pane == ModelPickerPane.Models ? Visibility.Collapsed : Visibility.Visible;
            var shown = pane + "|" + _state.Scope;
            if (shown != _shown)
            {
                _shown = shown;
                _message.Children.Clear();
                if (Message(pane, scope) is { } message) _message.Children.Add(message);
            }
            var rows = _state.Results.Select((r, i) => (object)new Row(i, r.Model.DisplayName,
                _state.Scope is null ? ProviderName(r.Provider) : null, r.Model.Free, r.Current,
                i == _state.Cursor && _state.Column == ModelPickerColumn.Models && r.Enabled, r.Enabled,
                r.Enabled ? r.Model.Id : r.Provider.Reason ?? ViewStrings.T("ModelUnavailable"))).ToList();
            _list.Update(rows);
        }

        private FrameworkElement? Message(ModelPickerPane pane, LocalModelProvider? scope) => pane switch
        {
            ModelPickerPane.Loading => Ui.EmptyState("\uE950", ViewStrings.T("NewSession_ModelLoading"), null, _p, spinner: true),
            ModelPickerPane.Empty => Ui.EmptyState("\uE950", ViewStrings.T("NewSession_ModelNone"), ViewStrings.T("ModelNoneDetail"), _p),
            ModelPickerPane.Failed => Ui.EmptyState(Glyph.Warning, ViewStrings.T("ModelLoadFailed"), null, _p,
                _retry is null ? null : ViewStrings.T("ModelRetry"), (_, _) => _retry?.Invoke()),
            ModelPickerPane.NoMatches => Ui.EmptyState(Glyph.Search, ViewStrings.T("ModelsEmpty"), null, _p),
            ModelPickerPane.Unavailable when scope is not null => Ui.EmptyState(Glyph.Warning, ViewStrings.T("ModelUnavailable"),
                (scope.IsPai ? _hostedNote : null) ?? scope.Reason, _p),
            ModelPickerPane.SignIn when scope is not null && _agent(scope) is { } agent => SignIn(agent, scope),
            _ => null,
        };

        // In place of models that could not be used.
        private FrameworkElement SignIn(LocalAgentUsage.Provider agent, LocalModelProvider provider)
        {
            var mark = AgentIcon.Create(agent.Id, 30);
            mark.HorizontalAlignment = HorizontalAlignment.Center;
            var column = Ui.Column(8, mark,
                Centered(ViewStrings.TF("Agent_SignInToUse", agent.Name), D1VTypography.RowTitle, _p.Text),
                Centered(ViewStrings.T("Agent_ModelsAfter"), D1VTypography.Caption, _p.SecondaryText));
            column.VerticalAlignment = VerticalAlignment.Center;
            if (AgentLogins.Parse(agent.Id) is { } login)
            {
                var button = Ui.Button(AgentText.SignInTitle(agent), (_, _) =>
                {
                    _flyout.Hide();
                    _agents!.SignInFromElsewhere(login, installing: !agent.IsInstalled);
                }, accent: true);
                button.HorizontalAlignment = HorizontalAlignment.Center;
                column.Children.Add(button);
            }
            // It may have a key D1V does not know about.
            var anyway = new HyperlinkButton { Content = ViewStrings.T("Agent_ShowModels"), HorizontalAlignment = HorizontalAlignment.Center, FontSize = D1VTypography.Caption };
            anyway.Click += (_, _) => { _state.ShowAnyway(provider); Show(); _search.Focus(FocusState.Programmatic); };
            column.Children.Add(anyway);
            return column;

            static TextBlock Centered(string text, double size, Brush brush)
            {
                var block = Ui.Text(text, size, brush, wrap: true);
                block.TextAlignment = TextAlignment.Center;
                return block;
            }
        }

        private void BuildProviders()
        {
            Add(null, ViewStrings.T("AllModels"), Ui.Icon("\uE71D", 14, _p.SecondaryText), null);
            for (var i = 0; i < _state.Providers.Count; i++)
            {
                var provider = _state.Providers[i];
                Add(i, ProviderName(provider), Icon(provider), provider.Reason);
            }

            void Add(int? index, string name, FrameworkElement icon, string? reason)
            {
                icon.Width = icon.Height = 16;
                var signedOut = Ui.Icon("\uE77B", 11, _p.TertiaryText);
                AutomationProperties.SetName(signedOut, ViewStrings.T("ModelSignedOut"));
                signedOut.Visibility = Visibility.Collapsed;
                var button = new Button
                {
                    Content = Ui.Columns("Auto,*,Auto", 8, icon, Ui.Text(name, D1VTypography.Caption, _p.Text), index is null ? null : signedOut),
                    HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    MinHeight = 32, Padding = new Thickness(8, 4, 8, 4), CornerRadius = new CornerRadius(4), BorderThickness = new Thickness(1),
                };
                D1V.Controls.UI.StyleButton(button, _p.Transparent, _p.IsHighContrast ? _p.Transparent : _p.Hover,
                    _p.IsHighContrast ? _p.Transparent : _p.Pressed, _p.Text);
                ToolTipService.SetToolTip(button, reason is null ? name : name + " — " + reason);
                AutomationProperties.SetName(button, name);
                button.Click += (_, _) =>
                {
                    _state.SetScope(index);
                    Show();
                    _search.Focus(FocusState.Programmatic);
                };
                _providerButtons.Add(button);
                _providers.Children.Add(button);
            }
        }

        private FrameworkElement Icon(LocalModelProvider provider)
        {
            if (provider.IsPai)
            {
                var logo = new Image();
                logo.Loaded += (_, _) => _ = LoadBrand(logo);
                return logo;
            }
            if (provider.Kind == LocalProviderKind.Agent && provider.Id is { } id && id.StartsWith("agent:", StringComparison.Ordinal))
                return AgentIcon.Create(id["agent:".Length..], 16);
            return Ui.Icon("\uE968", 14, _p.SecondaryText);
        }

        private FrameworkElement RowElement(bool twoLines)
        {
            var name = Ui.Text("", D1VTypography.RowTitle, _p.Text);
            var provider = Ui.Text("", D1VTypography.SectionLabel, _p.SecondaryText);
            var free = Ui.Text(ViewStrings.T("Free"), D1VTypography.SectionLabel, _p.Success);
            var check = Ui.Icon(Glyph.Check, 12, _p.Accent);
            // Three states that look different: the pointer's row is filled, the keyboard's row has the
            // accent bar as well, and the model in use has a check and a heavier name.
            var bar = new Border { Width = 3, Height = 16, CornerRadius = new CornerRadius(1.5), VerticalAlignment = VerticalAlignment.Center };
            var text = Ui.Column(0, name, twoLines ? provider : null);
            text.VerticalAlignment = VerticalAlignment.Center;
            var button = new Button
            {
                Content = Ui.Columns("Auto,*,Auto,Auto", 8, bar, text, free, check),
                HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Height = twoLines ? 44 : 32, Padding = new Thickness(2, 0, 8, 0), CornerRadius = new CornerRadius(4),
                BorderThickness = new Thickness(0), IsTabStop = false,
            };
            D1V.Controls.UI.StyleButton(button, _p.Transparent, _p.IsHighContrast ? _p.Transparent : _p.Hover,
                    _p.IsHighContrast ? _p.Transparent : _p.Pressed, _p.Text);
            button.Click += (s, _) =>
            {
                if (((Button)s).Tag is int i && i < _state.Results.Count && _state.Results[i].Enabled) Choose(_state.Results[i]);
            };
            return button;
        }

        private void Bind(FrameworkElement element, object item)
        {
            var row = (Row)item;
            var button = (Button)element;
            var grid = (Grid)button.Content;
            var text = (StackPanel)grid.Children[1];
            ((Border)grid.Children[0]).Background = !row.Active ? _p.Transparent : _p.IsHighContrast ? _p.OnAccent : _p.Accent;
            ((TextBlock)text.Children[0]).Text = row.Name;
            ((TextBlock)text.Children[0]).FontWeight = row.Current ? D1VTypography.SemiBold : Microsoft.UI.Text.FontWeights.Normal;
            if (row.Provider is not null && text.Children.Count > 1) ((TextBlock)text.Children[1]).Text = row.Provider;
            ((FrameworkElement)grid.Children[2]).Visibility = row.Free ? Visibility.Visible : Visibility.Collapsed;
            ((FrameworkElement)grid.Children[3]).Visibility = row.Current ? Visibility.Visible : Visibility.Collapsed;
            button.Tag = row.Index;
            button.Opacity = row.Enabled ? 1 : 0.5;
            button.Background = row.Active ? _p.Selected : _p.Transparent;
            if (_p.IsHighContrast)
            {
                ((TextBlock)text.Children[0]).Foreground = row.Active ? _p.OnAccent : _p.Text;
                if (text.Children.Count > 1) ((TextBlock)text.Children[1]).Foreground = row.Active ? _p.OnAccent : _p.SecondaryText;
                ((TextBlock)grid.Children[2]).Foreground = row.Active ? _p.OnAccent : _p.Success;
                ((FontIcon)grid.Children[3]).Foreground = row.Active ? _p.OnAccent : _p.Accent;
            }
            ToolTipService.SetToolTip(button, row.Tip);
            AutomationProperties.SetName(button, string.Join(", ",
                new[] { row.Name, row.Provider, row.Free ? ViewStrings.T("Free") : null }.Where(s => s is not null)));
            AutomationProperties.SetItemStatus(button, row.Current ? "selected" : "");
        }

        /// <summary>Scrolls the highlighted row into view and says it (the focus stays in the search field).</summary>
        private void Reveal()
        {
            var at = _state.Cursor;
            if (at < 0 || at >= _state.Results.Count || _state.Pane != ModelPickerPane.Models) return;
            if (_list.Repeater.GetOrCreateElement(at) is { } element)
            {
                element.UpdateLayout();
                element.StartBringIntoView(new BringIntoViewOptions { AnimationDesired = false });
            }
            var said = _state.Column == ModelPickerColumn.Providers
                ? _state.ScopeProvider is { } p ? ProviderName(p) : ViewStrings.T("AllModels")
                : _state.Results[at].Model.DisplayName;
            var key = _state.Column == ModelPickerColumn.Providers ? -2 - (_state.Scope ?? -1) : at;
            if (key == _announced) return;
            _announced = key;
            FrameworkElementAutomationPeer.FromElement(_search)?.RaiseNotificationEvent(AutomationNotificationKind.Other,
                AutomationNotificationProcessing.MostRecent, said, "D1V.ModelPicker");
        }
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
}
