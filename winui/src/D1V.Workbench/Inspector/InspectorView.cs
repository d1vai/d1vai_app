using System.ComponentModel;
using D1V.Controls;
using D1V.Controls.Diff;
using D1V.Controls.Markdown;
using D1V.Controls.Theme;
using D1V.Core.Composer;
using D1V.Core.Store;
using D1V.Core.Workbench;
using D1V.Workbench.Common;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace D1V.Workbench.Inspector;

/// <summary>
/// The side panel: browser-style tabs per session (remembered per session), the "+" menu (panes
/// not open, New Side Chat, Background Tasks with the running count), and the selected pane.
/// Panes are kept while their tab stays open, so a pane's scroll position and state survive
/// switching tabs. Terminal comes from <see cref="TerminalFactory"/> (the shell's ConPTY view).
/// Ctrl+Shift+D opens Changes, Ctrl+Shift+F Files, Ctrl+J Terminal.
/// </summary>
public sealed partial class InspectorView : UserControl
{
    private readonly WorkbenchServices _services;
    private readonly IWorkbenchNavigator _navigator;
    private readonly InspectorModel _model;
    private readonly InspectorTabStrip _strip;
    private readonly Grid _host;
    private readonly Dictionary<InspectorPane, FrameworkElement> _panes = [];
    private readonly FrameCoalescer _refresh;
    private string? _sessionId;

    public InspectorView(WorkbenchServices services, IWorkbenchNavigator navigator)
    {
        _services = services;
        _navigator = navigator;
        _model = services.Inspector;
        _strip = new InspectorTabStrip(registerCloseShortcut: false);
        _strip.TabSelected += (_, e) => { if (Pane(e.Text) is { } pane && _sessionId is { } id) _model.Select(pane, id); };
        _strip.TabClosed += (_, e) => { if (Pane(e.Text) is { } pane && _sessionId is { } id) _model.Close(pane, id); };
        _strip.TabAdded += (_, e) => OnAdd(e.Text);
        _host = new Grid();
        Content = Ui.Rows("Auto,*", _strip, _host);
        _refresh = new FrameCoalescer(Apply);
        Action<string> changed = id => { if (id == _sessionId) _refresh.Request(); };
        PropertyChangedEventHandler storeChanged = (_, e) =>
        {
            if (e.PropertyName is nameof(LocalAgentStore.ActiveTaskCountBySession) or nameof(LocalAgentStore.Sessions) or nameof(LocalAgentStore.ActiveTaskCount)) _refresh.Request();
        };
        // "/tasks", "/btw" and "Ask in side chat" in the composer ask for a pane through ComposerCenter.
        PropertyChangedEventHandler paneRequested = (_, e) =>
        {
            if (e.PropertyName is not (nameof(ComposerCenter.PaneRequest) or null)) return;
            if (ComposerCenter.Shared.PaneRequest is { } request && request.SessionId == _sessionId) Open(request.Pane);
        };
        Loaded += (_, _) =>
        {
            _model.Changed += changed;
            services.Store.PropertyChanged += storeChanged;
            ComposerCenter.Shared.PropertyChanged += paneRequested;
            Apply();
        };
        Unloaded += (_, _) =>
        {
            _model.Changed -= changed;
            services.Store.PropertyChanged -= storeChanged;
            ComposerCenter.Shared.PropertyChanged -= paneRequested;
            _refresh.Cancel();
        };
        ActualThemeChanged += (_, _) => OnThemeChanged();
        AddShortcut(VirtualKey.D, VirtualKeyModifiers.Control | VirtualKeyModifiers.Shift, InspectorPane.Changes);
        AddShortcut(VirtualKey.F, VirtualKeyModifiers.Control | VirtualKeyModifiers.Shift, InspectorPane.Files);
        AddShortcut(VirtualKey.J, VirtualKeyModifiers.Control, InspectorPane.Terminal);
    }

    /// <summary>Makes the Terminal pane for a session (the shell's ConPTY control); null shows a placeholder.</summary>
    public Func<string, FrameworkElement?>? TerminalFactory { get; set; }

    public string? SessionId => _sessionId;

    /// <summary>The tabs and mode of every session's panel.</summary>
    public InspectorModel Model => _model;

    /// <summary>The pane shown now (screenshots, tests).</summary>
    public FrameworkElement? CurrentPane => _host.Children.FirstOrDefault() as FrameworkElement;

    /// <summary>Shows the side panel of another session: its own tabs and panes.</summary>
    public void ShowSession(string? sessionId)
    {
        if (sessionId == _sessionId) return;
        _sessionId = sessionId;
        _images.Clear();
        RefreshCards();
        _host.Children.Clear();
        foreach (var pane in _panes.Values) Release(pane);
        _panes.Clear();
        Apply();
    }

    /// <summary>Opens (or selects) a pane of the current session.</summary>
    public void Open(InspectorPane pane)
    {
        if (_sessionId is { } id) _model.Open(pane, id);
        _refresh.Flush();
    }

    /// <summary>Closes the selected tab (Ctrl+W).</summary>
    public bool HasSelectedTab => _sessionId is { } id && _model.TabsFor(id).Selected is not null;

    public void HandleCloseShortcut(KeyRoutedEventArgs e)
    {
        static bool Down(VirtualKey key) =>
            (InputKeyboardSource.GetKeyStateForCurrentThread(key) & Windows.UI.Core.CoreVirtualKeyStates.Down) != 0;
        if (e.Key != VirtualKey.W || !Down(VirtualKey.Control) || Down(VirtualKey.Shift)
            || Down(VirtualKey.Menu) || Down(VirtualKey.LeftWindows) || Down(VirtualKey.RightWindows)) return;
        e.Handled = true;
        if (e.KeyStatus.WasKeyDown) return;
        if (_sessionId is not { } id || _model.TabsFor(id).Selected is not { } pane) return;
        _model.Close(pane, id);
        _refresh.Flush();
    }

    /// <summary>Applies pending changes now (screenshots).</summary>
    public void FlushPending()
    {
        _refresh.Cancel();
        Apply();
    }

    private void AddShortcut(VirtualKey key, VirtualKeyModifiers modifiers, InspectorPane pane)
    {
        var accelerator = new KeyboardAccelerator { Key = key, Modifiers = modifiers };
        accelerator.Invoked += (_, e) => { Open(pane); e.Handled = true; };
        KeyboardAccelerators.Add(accelerator);
        KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
    }

    /// <summary>A pane that will not be shown again lets go of what it listens to (a terminal's shell and canvas).</summary>
    private static void Release(FrameworkElement pane)
    {
        if (pane is IDisposable disposable) disposable.Dispose();
    }

    private static InspectorPane? Pane(string id) => InspectorPanes.FromRawValue(id);

    private void OnAdd(string id)
    {
        if (_sessionId is not { } sessionId) return;
        switch (id)
        {
            case "newSideChat":
                _model.Open(InspectorPane.SideChat, sessionId);
                _refresh.Flush();
                if (_panes.GetValueOrDefault(InspectorPane.SideChat) is SideChatPane side) side.StartNew();
                break;
            default:
                if (Pane(id) is { } pane) _model.Open(pane, sessionId);
                break;
        }
    }

    private void Apply()
    {
        if (_sessionId is not { } sessionId || _services.Store.Session(sessionId) is null)
        {
            _strip.Tabs = [];
            _strip.AddableTabs = [];
            _host.Children.Clear();
            _host.Children.Add(Ui.EmptyState(Glyph.Chat, ViewStrings.T("Inspector_NoSession"), null, Ui.PaletteOf(this)));
            return;
        }
        var tabs = _model.TabsFor(sessionId);
        if (_minimized.TryGetValue(sessionId, out var small) && small.RemoveWhere(p => tabs.Tabs.Contains(p)) > 0)
        {
            foreach (var restored in tabs.Tabs) _images.Remove(restored);
            RefreshCards();
        }
        if (_minimize != null) _minimize.IsEnabled = tabs.Selected != null;
        if (_expand != null) _expand.IsEnabled = tabs.Selected != null;
        _strip.Tabs = tabs.Tabs.Select(p => new InspectorTab(p.RawValue(), _model.Title(p, sessionId), InspectorPaneFactory.PaneGlyph(p))).ToList();
        _strip.AddableTabs = _model.AddMenu(sessionId).Select(item => new InspectorTab(
            item.IsNewSideChat ? "newSideChat" : item.Pane.RawValue(),
            item.Count > 0 ? $"{item.Title} ({item.Count})" : item.Title,
            item.IsNewSideChat ? Glyph.Add : InspectorPaneFactory.PaneGlyph(item.Pane), IsClosable: false)).ToList();
        _strip.SelectedId = tabs.Selected?.RawValue();

        // Drop panes whose tab closed.
        _host.Children.Clear();
        foreach (var gone in _panes.Keys.Where(p => !tabs.Tabs.Contains(p) && !Minimized(p)).ToList())
        {
            Release(_panes[gone]);
            _panes.Remove(gone);
        }
        // A closed panel makes nothing: a Terminal pane would start its shell and take the focus.
        if (_header is not null && _model.ModeFor(sessionId) == InspectorMode.Hidden) return;
        if (tabs.Selected is not { } selected)
        {
            Emptied?.Invoke();
            _host.Children.Add(Ui.EmptyState("", ViewStrings.T("Inspector_NoTabs"), ViewStrings.T("Inspector_NoTabsDetail"), Ui.PaletteOf(this)));
            return;
        }
        if (!_panes.TryGetValue(selected, out var pane))
        {
            pane = selected == InspectorPane.Terminal
                ? TerminalFactory?.Invoke(sessionId) ?? Ui.EmptyState(Glyph.Terminal, ViewStrings.T("Inspector_TerminalShell"), _services.Store.Session(sessionId)?.Cwd, Ui.PaletteOf(this))
                : InspectorPaneFactory.Create(selected, sessionId, _services, _navigator, () => _model.Close(InspectorPane.SideChat, sessionId))
                  ?? Ui.EmptyState(Glyph.Warning, selected.Title(), null, Ui.PaletteOf(this));
            _panes[selected] = pane;
        }
        _host.Children.Add(pane);
    }
}
