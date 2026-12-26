using System.ComponentModel;
using D1V.Controls;
using D1V.Controls.Theme;
using D1V.Core.Composer;
using D1V.Core.Localization;
using D1V.Core.Options;
using D1V.Core.Protocol;
using D1V.Core.Agents;
using D1V.Core.Store;
using D1V.Platform.Security;
using D1V.Platform.Storage;
using D1V.Workbench.Common;
using D1V.Workbench.Conversation;
using D1V.Workbench.NewSession;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;
using Windows.System;
using Windows.UI.Core;

namespace D1V.Workbench.Composer;

/// <summary>System services the composer uses; any can be missing (a headless host, tests).</summary>
public sealed class ComposerServices
{
    public IFilePickerService? FilePicker { get; init; }
    public IDropService? Drop { get; init; }
    public IUserConsentService? Consent { get; init; }
    public Func<IntPtr> WindowHandle { get; init; } = () => IntPtr.Zero;
}

/// <summary>
/// The message field of a session and of the New Session page (port of WorkbenchComposer.swift)
/// over Core's <see cref="ComposerSessionState"/>, which keeps the draft, the slash and mention
/// menus, prompt history, attachments, notices and sending. In a session it is one row (attach, a
/// growing field, Stop while a turn runs, Send) with the model, effort and permission pickers under
/// its right end, in the transcript's reading column. On the New Session page (a <c>draft</c>) the
/// field is tall, attach and Send sit under it, and the page owns the options. Mention chips read
/// as <c>@label</c> tokens in the field.
/// </summary>
public sealed class ConversationComposerView : UserControl
{
    private const double MaxFieldHeight = 220;
    private const double DraftMinHeight = 96;
    private const double DraftMaxHeight = 300;
    /// <summary>Every row and section header of the / and @ menus, so the list never ends on half a row.</summary>
    private const double MenuRowHeight = 32;
    private const double MenuWidth = 520;

    private readonly LocalAgentStore _store;
    private readonly ComposerServices _services;
    private readonly ComposerSessionState _state;
    private readonly bool _draft;
    private readonly TextBox _box;
    private readonly Button _attach;
    private readonly Button _send;
    private readonly Button _stop;
    private readonly Grid _sendHost = new() { VerticalAlignment = VerticalAlignment.Bottom };
    private readonly Grid _status = new() { ColumnSpacing = 8, Margin = new Thickness(4, 0, 4, 4), Visibility = Visibility.Collapsed };
    private readonly TextBlock _notice;
    private readonly FontIcon _noticeIcon = new() { FontFamily = D1VTypography.Icons, FontSize = 13, VerticalAlignment = VerticalAlignment.Center };
    private readonly HyperlinkButton _statusAction = new() { Padding = new Thickness(8, 2, 8, 2), FontSize = D1VTypography.Caption };
    private readonly Button _dismiss;
    private readonly StackPanel _attachments = new() { Orientation = Orientation.Horizontal, Spacing = 8 };
    private readonly ScrollViewer _attachmentsScroller;
    private readonly StackPanel _hint = new() { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
    private string _hintKey = "";
    private readonly Grid _options = new() { ColumnSpacing = 4, Margin = new Thickness(0, 4, 0, 0) };
    private readonly Button _model = ComposerOptionButtons.Create();
    private readonly Button _effort = ComposerOptionButtons.Create();
    private readonly Button _preset = ComposerOptionButtons.Create();
    private readonly Button _plan;
    private readonly StackPanel _column;
    private readonly Border _field;
    private readonly Popup _menuPopup = new() { IsLightDismissEnabled = false };
    private readonly StackPanel _menuRows = new();
    private readonly StackPanel _menuFooter = new();
    private readonly ScrollViewer _menuScroller;
    private readonly ComposerFieldSync _sync;
    private Action? _statusClick;
    private string _optionsKey = "";
    private bool _catalogFailed;
    private bool _catalogLoading;
    private bool _applying;
    private bool _confirming;
    private bool _confirmingSend;

    /// <param name="draft">The New Session page's composer (<see cref="ComposerCenter.DraftState"/>): then
    /// <paramref name="sessionId"/> is not used.</param>
    public ConversationComposerView(LocalAgentStore store, string sessionId, ComposerCenter? center = null, ComposerServices? services = null,
        ComposerSessionState? draft = null)
    {
        _store = store;
        _services = services ?? new ComposerServices();
        Center = draft?.Center ?? center ?? ComposerCenter.Shared;
        _draft = draft is not null;
        _state = draft ?? Center.State(sessionId, store);
        _sync = new ComposerFieldSync(_state);
        IsTabStop = false;

        _box = new TextBox
        {
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            MaxHeight = _draft ? DraftMaxHeight : MaxFieldHeight,
            MinHeight = _draft ? DraftMinHeight : 32,
            BorderThickness = new Thickness(0),
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            VerticalAlignment = _draft ? VerticalAlignment.Stretch : VerticalAlignment.Center,
            FontFamily = D1VTypography.Text,
            FontSize = D1VTypography.Body,
            Padding = new Thickness(4, 5, 4, 5),
            IsSpellCheckEnabled = true,
        };
        ScrollViewer.SetVerticalScrollBarVisibility(_box, ScrollBarVisibility.Auto);
        D1V.Controls.UI.SingleLinePlaceholder(_box);
        // The rounded field is the box the user sees: no second box inside it on hover or focus.
        _box.Resources["TextControlBorderThemeThicknessFocused"] = new Thickness(0);
        foreach (var key in new[] { "TextControlBackgroundPointerOver", "TextControlBackgroundFocused", "TextControlBorderBrushPointerOver", "TextControlBorderBrushFocused" })
            _box.Resources[key] = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        AutomationProperties.SetName(_box, _draft ? ViewStrings.T("NewSession_FirstMessage") : ConversationStrings.Get("MessageField"));
        _box.PreviewKeyDown += OnPreviewKeyDown;
        _box.TextChanged += OnTextChanged;
        _box.SelectionChanged += OnSelectionChanged;
        _box.TextCompositionStarted += (_, _) => _sync.CompositionStarted();
        _box.TextCompositionEnded += (_, _) =>
        {
            if (_applying) return;
            Show(_sync.CompositionEnded(ViewText, _box.SelectionStart, _box.SelectionLength));
        };
        _box.Paste += OnPaste;
        // The field only offers to paste text: a copied screenshot needs its own way in.
        _box.ContextFlyout = PasteAttachmentsFlyout();
        _box.SelectionFlyout = PasteAttachmentsFlyout();

        _attach = IconButton(Glyph.Add, ConversationStrings.Get("Attach"));
        _attach.Flyout = AttachMenu();
        _send = IconButton(Glyph.Up, ConversationStrings.Get("Send"));
        _send.Click += (_, _) =>
        {
            FlushText();
            Route(ComposerKeyRouter.Send(_state), queued: false);
        };
        _stop = IconButton(Glyph.Stop, ConversationStrings.Get("Stop"));
        _stop.Click += (_, _) => _state.Host.Interrupt(_state.SessionId);
        // A disabled button shows no tooltip: its wrapper does.
        _sendHost.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        _sendHost.Children.Add(_send);

        var row = new Grid { ColumnSpacing = 4, Padding = new Thickness(8, 6, 8, 6) };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        row.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        if (_draft)
        {
            Grid.SetColumnSpan(_box, 4);
            Grid.SetRow(_attach, 1);
            Grid.SetRow(_sendHost, 1);
            row.RowSpacing = 8;
            row.Padding = new Thickness(10);
        }
        Add(row, _attach, 0);
        Add(row, _box, _draft ? 0 : 1);
        Add(row, _stop, 2);
        Add(row, _sendHost, 3);
        _attach.VerticalAlignment = _stop.VerticalAlignment = VerticalAlignment.Bottom;

        var inner = new StackPanel { Spacing = 0 };
        _attachmentsScroller = new ScrollViewer
        {
            Content = _attachments, Margin = new Thickness(12, 10, 12, 0), Visibility = Visibility.Collapsed,
            HorizontalScrollMode = ScrollMode.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollMode = ScrollMode.Disabled, VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
        };
        inner.Children.Add(_attachmentsScroller);
        inner.Children.Add(row);
        _field = new Border { Child = inner, CornerRadius = new CornerRadius(_draft ? 16 : 14), BorderThickness = new Thickness(1) };

        _notice = new TextBlock
        {
            TextWrapping = TextWrapping.Wrap, FontFamily = D1VTypography.Text, FontSize = D1VTypography.Caption,
            VerticalAlignment = VerticalAlignment.Center,
        };
        AutomationProperties.SetLiveSetting(_notice, AutomationLiveSetting.Polite);
        _statusAction.Click += (_, _) => _statusClick?.Invoke();
        _dismiss = IconButton(Glyph.Close, ViewStrings.T("ComposerDismiss"), 24);
        _dismiss.Click += (_, _) => { _state.Error = null; _state.Notice = null; };
        _status.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _status.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        _status.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _status.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Add(_status, _noticeIcon, 0);
        Add(_status, _notice, 1);
        Add(_status, _statusAction, 2);
        Add(_status, _dismiss, 3);

        // Model (the one that gives way when narrow), effort, planning, permission mode, at the field's right end.
        _options.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _options.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        _options.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _options.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _options.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _plan = ComposerOptionButtons.CreatePlanChip(() =>
        {
            _state.TogglePlanning();
            // The chip goes away with its click: keep the focus by the field.
            FocusField();
        });
        _model.HorizontalAlignment = HorizontalAlignment.Right;
        _model.Click += (_, _) => OpenModels();
        Add(_options, _hint, 0);
        Add(_options, _model, 1);
        Add(_options, _effort, 2);
        Add(_options, _plan, 3);
        Add(_options, _preset, 4);
        _options.MinHeight = 28;

        _column = new StackPanel();
        if (!_draft) _column.Children.Add(new AgentSignInPrompt(store, () => _state.Session));
        // On the New Session page the status sits under the field, where the page's own reasons are.
        if (!_draft) _column.Children.Add(_status);
        _column.Children.Add(_field);
        if (_draft) _column.Children.Add(_status);
        if (!_draft) _column.Children.Add(_options);
        _status.Margin = _draft ? new Thickness(4, 4, 4, 0) : new Thickness(4, 0, 4, 4);
        Content = _column;
        if (!_draft) SizeChanged += (_, e) =>
        {
            ApplyColumn(e.NewSize.Width);
            ApplyHint(D1VPalette.For(ActualTheme));
        };

        _menuScroller = new ScrollViewer { Content = _menuRows, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        // The same corner, border and shadow as the app's flyouts.
        _menuPopup.Child = new Border
        {
            Child = new StackPanel { Children = { _menuScroller, _menuFooter } },
            CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1), Padding = new Thickness(4),
            Shadow = new ThemeShadow(), Translation = new System.Numerics.Vector3(0, 0, 32),
        };

        AllowDrop = true;
        DragOver += OnDragOver;
        DragLeave += (_, _) => _state.DropTargeted = false;
        Drop += OnDrop;

        // Listens only while on screen. A composer replaced before it was ever shown (the window
        // shows a session twice in one go when the sidebar selects it) gets no Unloaded: anything it
        // subscribed to here would keep it, and its page, in memory for good.
        var subscribed = false;
        ActualThemeChanged += (_, _) => ApplyAll();
        Loaded += (_, _) =>
        {
            if (!subscribed)
            {
                _state.PropertyChanged += OnStateChanged;
                _store.PropertyChanged += OnStoreChanged;
                subscribed = true;
            }
            _menuPopup.XamlRoot = XamlRoot;
            ApplyAll();
            LoadCatalog();
        };
        Unloaded += (_, _) =>
        {
            _menuPopup.IsOpen = false;
            if (!subscribed) return;
            _state.PropertyChanged -= OnStateChanged;
            _store.PropertyChanged -= OnStoreChanged;
            subscribed = false;
        };
        // Ctrl+. stops the turn from anywhere in the composer.
        var stopAccelerator = new KeyboardAccelerator { Key = (VirtualKey)190, Modifiers = VirtualKeyModifiers.Control };
        stopAccelerator.Invoked += (_, e) =>
        {
            e.Handled = ComposerKeyRouter.Handle(_state, ComposerViewKey.Period, false, true, false, _sync.IsComposing) == ComposerKeyOutcome.Handled;
        };
        KeyboardAccelerators.Add(stopAccelerator);
        var filesAccelerator = new KeyboardAccelerator { Key = VirtualKey.U, Modifiers = VirtualKeyModifiers.Control };
        filesAccelerator.Invoked += (_, e) =>
        {
            e.Handled = true;
            if (_state.CanAddAttachments) AsyncHandler.Run(() => Guarded(PickFilesAsync));
        };
        KeyboardAccelerators.Add(filesAccelerator);
        KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
        SizeChanged += (_, _) => { if (_menuPopup.IsOpen) ApplyMenu(D1VPalette.For(ActualTheme)); };
        // A first message that could not be sent when the session started waits for this composer.
        TakeReturnedDraft();
        Action<string> waiting = id => { if (id == _state.SessionId) DispatcherQueue.TryEnqueue(TakeReturnedDraft); };
        Unloaded += (_, _) => NewSessionDrafts.Waiting -= waiting;
        Loaded += (_, _) => { NewSessionDrafts.Waiting -= waiting; NewSessionDrafts.Waiting += waiting; TakeReturnedDraft(); };
        ApplyText(force: true);
    }

    /// <summary>Puts a returned first message (<see cref="NewSessionDrafts"/>) into the field, unless the user typed something already.</summary>
    private void TakeReturnedDraft()
    {
        if (NewSessionDrafts.Take(_state.SessionId) is not { } draft) return;
        _state.SetText(_state.Text.Length == 0 ? ComposerText.Plain(draft) : _state.Text + ComposerText.Plain("\n" + draft));
        ApplyText(force: true);
    }

    public ComposerCenter Center { get; }
    public ComposerSessionState State => _state;
    public TextBox Field => _box;

    public void FocusField() => _box.Focus(FocusState.Programmatic);

    /// <summary>The New Session page's say on Send: whether the session can start, and what the button says.</summary>
    public Func<(bool Enabled, string Help)>? DraftSend { get; set; }

    /// <summary>The page's state changed: asks <see cref="DraftSend"/> again.</summary>
    public void RefreshSend() => ApplyButtons(D1VPalette.For(ActualTheme));

    /// <summary>Lines the field up with the transcript's reading column (the shell insets this view's host).</summary>
    private void ApplyColumn(double width)
    {
        DependencyObject? host = this;
        while ((host = VisualTreeHelper.GetParent(host)) is not null and not ContentControl) { }
        var shell = host as FrameworkElement;
        var (left, right) = ComposerLayout.Padding(width, shell?.Margin.Left ?? 0, shell?.MaxWidth ?? double.PositiveInfinity,
            ConversationTranscriptView.ContentWidth);
        _column.Padding = new Thickness(left, 8, right, 4);
    }

    // MARK: Attach menu

    private MenuFlyout AttachMenu()
    {
        var files = Ui.MenuItem(ViewStrings.T("ComposerAddFiles"), Glyph.Attach, () => AsyncHandler.Run(() => Guarded(PickFilesAsync)));
        var paste = Ui.MenuItem(ViewStrings.T("ComposerPasteClipboard"), "\uE77F", () => AsyncHandler.Run(() => Guarded(PasteAttachmentsAsync)));
        files.KeyboardAcceleratorTextOverride = "Ctrl+U";
        paste.KeyboardAcceleratorTextOverride = "Ctrl+V";
        // Away from what is being typed: below the New Session page's + button, above a session's.
        var menu = new MenuFlyout
        {
            Placement = _draft ? FlyoutPlacementMode.BottomEdgeAlignedLeft : FlyoutPlacementMode.TopEdgeAlignedLeft, Items = { files, paste },
        };
        menu.Opening += (_, _) =>
        {
            files.IsEnabled = _services.FilePicker is not null;
            paste.IsEnabled = _services.Drop is not null && ClipboardHoldsOnlyAttachments();
        };
        return menu;
    }

    // MARK: Text

    /// <summary>The box's text with <c>\n</c> line breaks (the TextBox stores <c>\r</c>).</summary>
    private string ViewText => _box.Text.Replace('\r', '\n');

    // The box owns what the user types; ComposerFieldSync decides when the model may be written back
    // (never during an IME composition, never from a stale selection: see its remarks).
    private void OnTextChanged(object sender, TextChangedEventArgs e)
    {
        if (_applying) return;
        // The model may read differently from the box (a chip removed whole): then it is shown.
        Show(_sync.ViewTextChanged(ViewText, _box.SelectionStart, _box.SelectionLength));
    }

    /// <summary>
    /// TextChanged arrives after the keys that caused it: Enter right behind the last characters (fast
    /// typing, a paste, a slow frame) would send the draft without them. Takes the box's text first.
    /// </summary>
    private void FlushText()
    {
        if (!_sync.IsComposing) OnTextChanged(_box, null!);
    }

    private void OnSelectionChanged(object sender, RoutedEventArgs e)
    {
        if (_applying) return;
        _sync.ViewSelectionChanged(ViewText, _box.SelectionStart, _box.SelectionLength);
    }

    /// <summary>Shows the model's draft in the box when it changed elsewhere (a recalled message, an accepted menu row, a restored or cleared draft).</summary>
    private void ApplyText(bool force) => Show(_sync.ModelChanged(ViewText, _box.SelectionStart, _box.SelectionLength, force));

    private void Show(ComposerFieldSync.FieldContent? content)
    {
        if (content is not { } c) return;
        var shown = c.Text.Replace('\n', '\r');
        _applying = true;
        try
        {
            if (_box.Text != shown) _box.Text = shown;
            _box.Select(c.SelectionStart, c.SelectionLength);
        }
        finally { _applying = false; }
    }

    // MARK: Keys

    private void OnPreviewKeyDown(object sender, KeyRoutedEventArgs e)
    {
        var key = e.Key switch
        {
            VirtualKey.Enter => ComposerViewKey.Enter,
            VirtualKey.Up => ComposerViewKey.Up,
            VirtualKey.Down => ComposerViewKey.Down,
            VirtualKey.Tab => ComposerViewKey.Tab,
            VirtualKey.Escape => ComposerViewKey.Escape,
            (VirtualKey)190 => ComposerViewKey.Period,
            _ => ComposerViewKey.Other,
        };
        // A clipboard without text raises no Paste event on a TextBox.
        if ((e.Key == VirtualKey.V && Down(VirtualKey.Control) && !Down(VirtualKey.Menu)) || (e.Key == VirtualKey.Insert && Down(VirtualKey.Shift)))
        {
            if (ClipboardHoldsOnlyAttachments())
            {
                e.Handled = true;
                AsyncHandler.Run(() => Guarded(PasteAttachmentsAsync));
            }
            return;
        }
        if (key == ComposerViewKey.Other) return;
        if (key is ComposerViewKey.Enter or ComposerViewKey.Tab && e.Key != (VirtualKey)229) FlushText();
        // VK_PROCESSKEY: an input method is taking the key.
        var ime = _sync.IsComposing || e.Key == (VirtualKey)229 || e.OriginalKey == (VirtualKey)229;
        var text = _box.Text;
        var caret = _box.SelectionStart;
        var firstLine = text.LastIndexOf('\r', Math.Max(0, Math.Min(caret, text.Length) - 1)) < 0 || caret == 0;
        var lastLine = text.IndexOf('\r', Math.Min(caret, text.Length)) < 0;
        var control = Down(VirtualKey.Control);
        var outcome = ComposerKeyRouter.Handle(_state, key, Down(VirtualKey.Shift), control, Down(VirtualKey.Menu), ime, firstLine, lastLine);
        if (outcome != ComposerKeyOutcome.NotHandled) e.Handled = true;
        Route(outcome, queued: control);
    }

    /// <summary>Asks before sending a draft that runs a destructive command (<c>/archive</c>); Cancel is the default.</summary>
    private void Route(ComposerKeyOutcome outcome, bool queued)
    {
        if (outcome == ComposerKeyOutcome.ConfirmSend) _ = ConfirmSendAsync(queued);
    }

    private async Task ConfirmSendAsync(bool queued)
    {
        if (_confirmingSend || XamlRoot is null) return;
        _confirmingSend = true;
        try
        {
            var title = _state.Session?.Title ?? string.Empty;
            var dialog = new ContentDialog
            {
                Title = ViewStrings.TF("Archive_Title", title),
                Content = new TextBlock { Text = ViewStrings.T("Archive_Message"), TextWrapping = TextWrapping.Wrap },
                PrimaryButtonText = ViewStrings.T("Menu_Archive"),
                CloseButtonText = ViewStrings.T("Common_Cancel"),
                // Archiving is the destructive choice: Enter (and the initial focus) lands on Cancel.
                DefaultButton = ContentDialogButton.Close,
                XamlRoot = XamlRoot,
                RequestedTheme = ActualTheme,
            };
            if (await D1V.Controls.UI.ShowDialogAsync(dialog) == ContentDialogResult.Primary
                && ComposerSlashCommands.PendingConfirmation(_state) is not null)
                ComposerKeyRouter.SendConfirmed(_state, queued);
        }
        catch (Exception error)
        {
            _state.Error = error.Message;
        }
        finally
        {
            _confirmingSend = false;
            FocusField();
        }
    }

    private static bool Down(VirtualKey key) =>
        InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(CoreVirtualKeyStates.Down);

    // MARK: Attachments

    private async Task PickFilesAsync()
    {
        if (_services.FilePicker is not { } picker) return;
        var files = await picker.PickFilesAsync(_services.WindowHandle());
        if (files.Count > 0) _state.AcceptFiles(files);
        FocusField();
    }

    private static bool ClipboardHoldsOnlyAttachments()
    {
        try
        {
            var content = Clipboard.GetContent();
            return ComposerPaste.OnlyAttachments(content.Contains(StandardDataFormats.Text),
                content.Contains(StandardDataFormats.Bitmap), content.Contains(StandardDataFormats.StorageItems));
        }
        catch (Exception)
        {
            // Held by another app: the field's own paste says so if there was text.
            return false;
        }
    }

    private async Task PasteAttachmentsAsync()
    {
        if (_services.Drop is { } drop) Accept(await drop.ReadClipboardAsync(), isDrop: false);
    }

    private TextCommandBarFlyout PasteAttachmentsFlyout()
    {
        var flyout = new TextCommandBarFlyout();
        var paste = new AppBarButton { Label = L.T("Paste"), Icon = new SymbolIcon(Symbol.Paste) };
        paste.Click += (_, _) =>
        {
            flyout.Hide();
            AsyncHandler.Run(() => Guarded(PasteAttachmentsAsync));
        };
        flyout.Opening += (_, _) =>
        {
            flyout.PrimaryCommands.Remove(paste);
            if (_services.Drop is not null && ClipboardHoldsOnlyAttachments()) flyout.PrimaryCommands.Add(paste);
        };
        return flyout;
    }

    private async void OnPaste(object sender, TextControlPasteEventArgs e)
    {
        // The clipboard can be locked by another app (CLIPBRD_E_CANT_OPEN) or hold data that will
        // not convert: say so in the composer instead of letting the exception escape.
        try
        {
            var content = Clipboard.GetContent();
            if (content.Contains(StandardDataFormats.StorageItems) || content.Contains(StandardDataFormats.Bitmap))
            {
                e.Handled = true;
                if (_services.Drop is { } drop) Accept(await drop.ReadClipboardAsync(), isDrop: false);
                return;
            }
            if (!content.Contains(StandardDataFormats.Text)) return;
            // A long paste becomes a card instead of filling the field.
            e.Handled = true;
            var text = await content.GetTextAsync();
            if (!_state.AcceptLongText(text)) _box.SelectedText = text;
        }
        catch (Exception error)
        {
            e.Handled = true;
            _state.Error = ConversationStrings.Format("PasteFailed", error.Message);
        }
    }

    /// <summary>Runs an async handler and shows its failure in the composer (handlers are async void).</summary>
    private async Task Guarded(Func<Task> action)
    {
        try { await action(); }
        catch (Exception error) { _state.Error = error.Message; }
    }

    private void OnDragOver(object sender, DragEventArgs e)
    {
        if (_services.Drop is not { } drop || !drop.CanAccept(e.DataView)) return;
        e.AcceptedOperation = DataPackageOperation.Copy;
        e.DragUIOverride.Caption = ConversationStrings.Get("DropToAttach");
        e.Handled = true;
        _state.DropTargeted = true;
    }

    private async void OnDrop(object sender, DragEventArgs e)
    {
        _state.DropTargeted = false;
        if (_services.Drop is not { } drop) return;
        // The page around the field must not take the same files again.
        e.Handled = true;
        var deferral = e.GetDeferral();
        try { Accept(await drop.ReadAsync(e.DataView), isDrop: true); }
        catch (Exception error) { _state.Error = error.Message; }
        finally { deferral.Complete(); }
    }

    private void Accept(DropPayload payload, bool isDrop)
    {
        var paths = payload.Files.Concat(payload.Images).Concat(payload.Folders).ToList();
        if (paths.Count > 0) _state.AcceptFiles(paths, isDrop);
        if (payload.Text is { Length: > 0 } text && !_state.AcceptLongText(text)) _state.TypeText(text);
        FocusField();
    }

    private void ApplyAttachments(D1VPalette p)
    {
        _attachments.Children.Clear();
        foreach (var attachment in _state.Attachments)
        {
            var name = attachment.PastedText is { } pasted ? FirstLine(pasted) : attachment.Name;
            var label = attachment.Status switch
            {
                ComposerAttachmentStatus.Preparing => name + " · " + ConversationStrings.Get("Preparing"),
                ComposerAttachmentStatus.Failed => name + " · " + attachment.FailureMessage,
                _ => name,
            };
            var glyph = attachment.Kind == LocalAttachmentKind.Image ? Glyph.Picture : attachment.PastedText is not null ? Glyph.Page : Glyph.Document;
            var remove = IconButton(Glyph.Close, ConversationStrings.Get("RemoveAttachment"), 24);
            var id = attachment.Id;
            remove.Click += (_, _) => _state.RemoveAttachment(id);
            var text = UI.Text(label, D1VTypography.Caption, attachment.IsFailed ? p.Failure : p.Text);
            text.MaxWidth = 220;
            text.TextTrimming = TextTrimming.CharacterEllipsis;
            var chip = new Border
            {
                Child = UI.Row(6, UI.Icon(glyph, 12, p.SecondaryText), text, remove),
                Padding = new Thickness(8, 2, 2, 2),
                CornerRadius = new CornerRadius(8),
                Background = p.Fill,
                BorderBrush = attachment.IsFailed ? p.Failure : p.Divider,
                BorderThickness = new Thickness(1),
            };
            if (attachment.PastedText is { } full) ToolTipService.SetToolTip(chip, full.Length > 600 ? full[..600] + "…" : full);
            AutomationProperties.SetName(chip, label);
            _attachments.Children.Add(chip);
        }
        _attachmentsScroller.Visibility = _state.Attachments.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private static string FirstLine(string text)
    {
        var line = text.TrimStart().Split('\n')[0].Trim();
        return line.Length > 40 ? line[..40] + "…" : line;
    }

    // MARK: Menu

    private void ApplyMenu(D1VPalette p)
    {
        if (_state.Menu is not { } menu || menu.Items.Count == 0 && !menu.IsSearching)
        {
            _menuPopup.IsOpen = false;
            return;
        }
        _menuRows.Children.Clear();
        _menuFooter.Children.Clear();
        var width = Math.Max(200, Math.Min(MenuWidth, _field.ActualWidth - 12));
        string? section = null;
        FrameworkElement? selected = null;
        if (menu.Title is { } title) _menuRows.Children.Add(SectionHeader(title, p));
        for (var i = 0; i < menu.Items.Count; i++)
        {
            var item = menu.Items[i];
            // A menu of one section has its title already: the section header would repeat it.
            if (item.Section != section && item.Section.Length > 0 && item.Section != menu.Title)
            {
                section = item.Section;
                _menuRows.Children.Add(SectionHeader(section, p));
            }
            var isSelected = i == menu.Selection;
            var titleText = UI.Text(item.Title, D1VTypography.RowTitle, item.IsEnabled ? p.Text : p.TertiaryText);
            titleText.MaxWidth = width * 0.55;
            titleText.TextTrimming = TextTrimming.CharacterEllipsis;
            var detail = item.Detail is { Length: > 0 } d ? UI.Text(d, D1VTypography.Caption, p.SecondaryText) : null;
            if (detail is not null) detail.TextTrimming = TextTrimming.CharacterEllipsis;
            var hint = item.Hint is { Length: > 0 } h ? UI.Text(h, D1VTypography.Caption, p.TertiaryText) : null;
            var check = item.IsCurrent ? UI.Icon(Glyph.Check, 12, p.Accent) : null;
            var free = item.IsFree ? UI.Text(ViewStrings.T("Free"), D1VTypography.Caption, p.Accent) : null;
            var icon = ComposerOptionButtons.Icon(ComposerIcons.Menu(item.SystemImage), 13);
            var content = UI.Columns("auto,auto,*,auto,auto,auto", 8, icon, titleText, detail, free, hint, check);
            foreach (var part in content.Children.OfType<FrameworkElement>()) part.VerticalAlignment = VerticalAlignment.Center;
            var button = new Button
            {
                Content = content,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(8, 0, 8, 0),
                CornerRadius = new CornerRadius(4),
                BorderThickness = new Thickness(0),
                IsEnabled = item.IsEnabled,
                IsTabStop = false,
                Width = width,
                Height = MenuRowHeight,
            };
            UI.StyleButton(button, isSelected ? p.Selected : p.Transparent, p.Hover, p.Pressed, p.Text);
            var index = i;
            button.Click += (_, _) =>
            {
                // A command row only completes into the field; it runs on send.
                if (_state.Menu?.Items.ElementAtOrDefault(index) is { } chosen) ComposerSlashCommands.Accept(_state, chosen);
                FocusField();
            };
            AutomationProperties.SetName(button, item.Detail is { } dd ? item.Title + ", " + dd : item.Title);
            if (isSelected) { selected = button; AutomationProperties.SetItemStatus(button, "selected"); }
            _menuRows.Children.Add(button);
        }
        if (menu.IsSearching && menu.Items.Count == 0) _menuRows.Children.Add(SectionHeader(ConversationStrings.Get("SessionLoading"), p));
        // A note under the rows, e.g. a permission change waiting for the next turn.
        if (menu.Footer is { Length: > 0 } footer)
            _menuFooter.Children.Add(new Border
            {
                Padding = new Thickness(8, 6, 8, 4), MaxWidth = width, Child = UI.Text(footer, D1VTypography.Caption, p.SecondaryText, wrap: true),
            });
        if (_menuPopup.Child is Border border)
        {
            border.Background = p.Surface;
            border.BorderBrush = p.Divider;
        }
        if (XamlRoot is null) return;
        _menuPopup.XamlRoot = XamlRoot;
        _menuPopup.PlacementTarget = _field;
        // Under the New Session page's field is room; above it is the title.
        _menuScroller.MaxHeight = MenuRowHeight * (_draft ? 7 : 10);
        _menuPopup.DesiredPlacement = _draft ? PopupPlacementMode.BottomEdgeAlignedLeft : PopupPlacementMode.TopEdgeAlignedLeft;
        _menuPopup.IsOpen = true;
        selected?.StartBringIntoView(new BringIntoViewOptions { AnimationDesired = false });
    }

    private static Border SectionHeader(string text, D1VPalette p)
    {
        var header = UI.Text(text, D1VTypography.SectionLabel, p.TertiaryText, D1VTypography.Medium);
        header.VerticalAlignment = VerticalAlignment.Bottom;
        return new Border { Height = MenuRowHeight, Padding = new Thickness(8, 0, 8, 6), Child = header };
    }

    // MARK: State

    private void OnStateChanged(object? sender, PropertyChangedEventArgs e)
    {
        var p = D1VPalette.For(ActualTheme);
        switch (e.PropertyName)
        {
            case nameof(ComposerSessionState.Text):
            case nameof(ComposerSessionState.Selection):
                if (!_applying) ApplyText(force: false);
                ApplyButtons(p);
                break;
            case nameof(ComposerSessionState.IsEmpty):
            case nameof(ComposerSessionState.CanSend):
            case nameof(ComposerSessionState.IsSending):
                ApplyButtons(p);
                break;
            case nameof(ComposerSessionState.Attachments):
                ApplyAttachments(p);
                ApplyButtons(p);
                break;
            case nameof(ComposerSessionState.Menu):
                ApplyMenu(p);
                break;
            case nameof(ComposerSessionState.Error):
            case nameof(ComposerSessionState.Notice):
                ApplyNotice(p);
                break;
            case nameof(ComposerSessionState.FocusRequest):
                FocusField();
                break;
            case nameof(ComposerSessionState.ConfirmingBypass):
                // On the New Session page the page confirms.
                if (_state.ConfirmingBypass && !_draft) _ = ConfirmBypassAsync();
                break;
            case nameof(ComposerSessionState.DropTargeted):
                ApplyFieldBorder(p);
                break;
        }
    }

    private void OnStoreChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(LocalAgentStore.Sessions) or nameof(LocalAgentStore.Connection) or nameof(LocalAgentStore.ModelCatalogs))
        {
            var p = D1VPalette.For(ActualTheme);
            if (e.PropertyName == nameof(LocalAgentStore.Connection))
            {
                ApplyNotice(p);
                LoadCatalog();
            }
            ApplyButtons(p);
            ApplyOptions(p);
        }
    }

    private void ApplyAll()
    {
        var p = D1VPalette.For(ActualTheme);
        _field.Background = p.Surface;
        ApplyFieldBorder(p);
        _box.Foreground = p.Text;
        _optionsKey = "";
        ApplyText(force: true);
        ApplyAttachments(p);
        ApplyButtons(p);
        ApplyOptions(p);
        ApplyNotice(p);
        ApplyMenu(p);
    }

    private void ApplyFieldBorder(D1VPalette p)
    {
        _field.BorderBrush = _state.DropTargeted ? p.Accent : p.Divider;
        _field.BorderThickness = new Thickness(_state.DropTargeted ? 2 : 1);
    }

    private void ApplyButtons(D1VPalette p)
    {
        var running = _state.IsTurnRunning;
        var hasContent = !_state.IsEmpty || _state.Attachments.Count > 0;
        var (showsStop, showsSend) = ComposerKeyRouter.TrailingButtons(running, hasContent);
        _stop.Visibility = showsStop ? Visibility.Visible : Visibility.Collapsed;
        _sendHost.Visibility = showsSend || _state.IsSending ? Visibility.Visible : Visibility.Collapsed;

        var connected = _state.Host.Connection.IsConnected;
        var draft = DraftSend?.Invoke();
        var enabled = _state.CanSend && (draft?.Enabled ?? true);
        _send.IsEnabled = enabled;
        _send.Content = _state.IsSending
            ? new ProgressRing { IsActive = true, Width = 16, Height = 16, MinWidth = 16, MinHeight = 16 }
            : new FontIcon { Glyph = Glyph.Up, FontFamily = D1VTypography.Icons, FontSize = 14 };
        var title = draft is not null ? ViewStrings.T("NewSession_Start") : ConversationStrings.Get("Send");
        var detail = draft is { } d ? d.Help
            : !connected ? ViewStrings.T("ComposerNotConnected")
            : _state.HasPendingEncodes ? ViewStrings.T("ComposerSendsWhenReady")
            : running ? ViewStrings.T("ComposerSendRunning") : null;
        ActionTooltip.Attach(_sendHost, title, detail);
        AutomationProperties.SetName(_send, title);
        AutomationProperties.SetHelpText(_send, detail ?? "");

        UI.StyleButton(_send, enabled ? p.Accent : p.Fill, p.Accent, p.Accent, enabled ? p.OnAccent : p.TertiaryText);
        // One primary button: Send when there is something to send, else Stop.
        if (showsSend) UI.StyleButton(_stop, p.Transparent, p.Hover, p.Pressed, p.Text, border: p.Divider);
        else UI.StyleButton(_stop, p.Text, p.SecondaryText, p.SecondaryText, p.Page);
        _stop.BorderThickness = new Thickness(showsSend ? 1 : 0);
        ApplyHint(p);
        UI.StyleButton(_attach, p.Transparent, p.Hover, p.Pressed, p.SecondaryText, p.Text);
        _box.PlaceholderText = _draft ? ViewStrings.T("NewSession_Placeholder") : ComposerKeyRouter.Placeholder(running);
        _attach.IsEnabled = _state.CanAddAttachments;
    }

    // MARK: Options

    private void ApplyOptions(D1VPalette p)
    {
        if (_draft || _state.Session is not { } session)
        {
            _options.Visibility = Visibility.Collapsed;
            return;
        }
        _options.Visibility = Visibility.Visible;
        var model = _state.CurrentCatalog?.Provider(session.Provider)?.Model(session.Model);
        var title = model?.DisplayName ?? (session.Model.Length > 0 ? session.Model
            : _state.CurrentCatalog?.Default?.Model is { Length: > 0 } fallback ? fallback : L.T("Default"));
        var hasEffort = model?.SupportsEffort != false;
        var nextTurn = ComposerOptions.PresetAppliesNextTurn(session.Provider, session.State);
        // The sessions list changes all the time while a turn runs: rebuilding then would close an open menu.
        var key = string.Join("|", session.Id, title, hasEffort, session.Effort, session.Preset, session.Plan, nextTurn, ActualTheme);
        if (key == _optionsKey) return;
        _optionsKey = key;

        ComposerOptionButtons.Show(_model, ComposerOptionButtons.ModelGlyph, title, ConversationStrings.Get("Model"), p, maxTitle: 240);
        _effort.Visibility = hasEffort ? Visibility.Visible : Visibility.Collapsed;
        var effort = session.Effort ?? LocalEffort.Medium;
        ComposerOptionButtons.Show(_effort, ComposerOptionButtons.EffortGlyph, effort.Title(), ConversationStrings.Get("Effort"), p);
        _effort.Flyout = ComposerOptionButtons.EffortMenu(effort, value =>
            Pick(new ComposerMenuItem("effort", "", value.Title(), new ComposerMenuAction.Effort(value), "")));
        ComposerOptionButtons.Show(_preset, ComposerIcons.Preset(session.Preset), ComposerOptions.PresetTitle(session.Preset),
            ConversationStrings.Get("Permissions"), p, session.Preset == LocalPermissionPreset.FullAccess ? p.Waiting : null);
        ComposerOptionButtons.ShowPlan(_plan, session.Plan, p);
        _preset.Flyout = ComposerOptionButtons.PresetMenu(session.Preset, value =>
            Pick(new ComposerMenuItem("mode", "", ComposerOptions.PresetTitle(value), new ComposerMenuAction.Preset(value), "")),
            session.Plan, _state.TogglePlanning,
            nextTurn ? L.T("Changes apply from the next turn") : null);

        void Pick(ComposerMenuItem item) => _state.Accept(item);
    }

    private void OpenModels()
    {
        if (_state.Session is not { } session) return;
        var state = _state;
        async Task<LocalModelsListResult?> Read()
        {
            await LoadCatalogAsync(session.Cwd);
            return state.CurrentCatalog;
        }
        ModelBrowser.Create(state.CurrentCatalog, session.Provider, session.Model, (m, pr) =>
        {
            if (state.Session?.Id != session.Id) return;
            state.PickModel(m, pr);
            FocusField();
        }, agents: AgentUsageCenter.For(_store), load: Read).ShowAt(_model);
    }

    /// <summary>The model's name and the picker need the folder's catalogue.</summary>
    private void LoadCatalog()
    {
        if (_draft || _state.Session is not { } session || _state.CurrentCatalog is not null || !_store.Connection.IsConnected) return;
        AsyncHandler.Run(() => LoadCatalogAsync(session.Cwd));
    }

    private async Task LoadCatalogAsync(string cwd)
    {
        if (_catalogLoading) return;
        _catalogLoading = true;
        try
        {
            // An older background service has no model list at all: that is not a failure.
            _catalogFailed = await _store.LoadCatalogAsync(cwd) is null && _state.CurrentCatalog is null && _store.SupportsOptions != false;
        }
        catch (Exception)
        {
            _catalogFailed = true;
        }
        finally
        {
            _catalogLoading = false;
            var p = D1VPalette.For(ActualTheme);
            ApplyOptions(p);
            ApplyNotice(p);
        }
    }

    /// <summary>The line beside the field: an error, a command's notice, or why nothing can be sent.</summary>
    private void ApplyNotice(D1VPalette p)
    {
        string? text = null, action = null;
        var brush = p.SecondaryText;
        var (glyph, tint) = (Glyph.Info, p.SecondaryText);
        var dismiss = false;
        _statusClick = null;
        if (_state.Error is { Length: > 0 } error)
        {
            (text, brush, dismiss, glyph, tint) = (error, p.Text, true, Glyph.Warning, p.Failure);
        }
        else if (!_draft && !_state.Host.Connection.IsConnected)
        {
            (text, glyph, tint) = (ViewStrings.T("ComposerNotConnected"), Glyph.Warning, p.Waiting);
        }
        else if (_state.Notice is { } notice)
        {
            (text, dismiss) = (notice.Text, true);
            if (notice.SessionId is { } id)
            {
                action = ViewStrings.T("ComposerOpen");
                _statusClick = () => _store.SelectedSessionId = id;
            }
        }
        _status.Visibility = text is null ? Visibility.Collapsed : Visibility.Visible;
        AutomationProperties.SetLiveSetting(_notice, _state.Error is null ? AutomationLiveSetting.Polite : AutomationLiveSetting.Assertive);
        _notice.Text = text ?? "";
        _notice.Foreground = brush;
        (_noticeIcon.Glyph, _noticeIcon.Foreground) = (glyph, tint);
        _statusAction.Content = action;
        _statusAction.Visibility = action is null ? Visibility.Collapsed : Visibility.Visible;
        _dismiss.Visibility = dismiss ? Visibility.Visible : Visibility.Collapsed;
        UI.StyleButton(_dismiss, p.Transparent, p.Hover, p.Pressed, p.TertiaryText, p.Text);
        ApplyHint(p);
    }

    /// <summary>
    /// The left end of the options row, which is there anyway, so nothing moves when it comes and goes:
    /// that the models could not be read, else how Enter sends while a turn runs.
    /// </summary>
    private void ApplyHint(D1VPalette p)
    {
        if (_draft) return;
        var failed = _catalogFailed && _state.CurrentCatalog is null && _state.Session is not null && _store.Connection.IsConnected;
        var hasContent = !_state.IsEmpty || _state.Attachments.Count > 0;
        var text = failed ? ViewStrings.T("ModelLoadFailedShort")
            : _state.IsTurnRunning && hasContent && ActualWidth >= 480 ? ViewStrings.T("ComposerRunningHint") : null;
        var key = string.Join("|", text, failed, ActualTheme);
        if (key == _hintKey) return;
        _hintKey = key;
        _hint.Children.Clear();
        if (text is null) return;
        if (failed) _hint.Children.Add(UI.Icon(Glyph.Warning, 12, p.Waiting));
        var label = UI.Text(text, D1VTypography.Caption, p.SecondaryText);
        label.VerticalAlignment = VerticalAlignment.Center;
        label.TextTrimming = TextTrimming.CharacterEllipsis;
        _hint.Children.Add(label);
        if (!failed) return;
        var retry = new HyperlinkButton { Content = ViewStrings.T("ModelRetry"), Padding = new Thickness(4, 2, 4, 2), FontSize = D1VTypography.Caption };
        retry.Click += (_, _) =>
        {
            if (_state.Session is { } session) AsyncHandler.Run(() => LoadCatalogAsync(session.Cwd));
        };
        _hint.Children.Add(retry);
    }

    // MARK: Bypass Permissions

    /// <summary>
    /// The first time Bypass Permissions is picked: Windows Hello when it is set up, else a dialog
    /// (BypassPermissionsConfirmation on the Mac). Confirmed once, it is not asked again.
    /// </summary>
    private async Task ConfirmBypassAsync()
    {
        if (_confirming) return;
        _confirming = true;
        try
        {
            if (await BypassConfirmation.ConfirmAsync(_services, XamlRoot, ActualTheme))
            {
                _store.PresetMemory.ConfirmBypass();
                _store.SetPreset(_state.SessionId, LocalPermissionPreset.FullAccess);
            }
        }
        catch (Exception error)
        {
            _state.Error = error.Message;
        }
        finally
        {
            _confirming = false;
            _state.ConfirmingBypass = false;
            FocusField();
        }
    }

    // MARK: Helpers

    private static Button IconButton(string glyph, string name, double size = 32)
    {
        var button = new Button
        {
            Content = new FontIcon { Glyph = glyph, FontFamily = D1VTypography.Icons, FontSize = size > 28 ? 14 : 10 },
            Width = size,
            Height = size,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(size / 2),
            BorderThickness = new Thickness(0),
        };
        AutomationProperties.SetName(button, name);
        if (size <= 24) ToolTipService.SetToolTip(button, name);
        else if (glyph != Glyph.Up) ActionTooltip.Attach(button, name);
        return button;
    }

    private static void Add(Grid grid, FrameworkElement element, int column)
    {
        Grid.SetColumn(element, column);
        grid.Children.Add(element);
    }
}

/// <summary>Bypass Permissions confirmation: Windows Hello through the platform's consent service, a dialog when Hello is not set up.</summary>
public static class BypassConfirmation
{
    public static async Task<bool> ConfirmAsync(ComposerServices services, XamlRoot? root, ElementTheme theme)
    {
        if (services.Consent is { } consent && await consent.IsAvailableAsync())
        {
            var result = await consent.RequestAsync(services.WindowHandle(), ConversationStrings.Get("BypassConsent"));
            if (result == ConsentResult.Verified) return true;
            if (result != ConsentResult.Unavailable) return false;
        }
        if (root is null) return false;
        var dialog = new ContentDialog
        {
            Title = ConversationStrings.Get("BypassTitle"),
            Content = new TextBlock { Text = ConversationStrings.Get("BypassMessage"), TextWrapping = TextWrapping.Wrap },
            PrimaryButtonText = ConversationStrings.Get("BypassConfirm"),
            CloseButtonText = ConversationStrings.Get("Cancel"),
            DefaultButton = ContentDialogButton.Close,
            XamlRoot = root,
            RequestedTheme = theme,
        };
        return await D1V.Controls.UI.ShowDialogAsync(dialog) == ContentDialogResult.Primary;
    }
}
