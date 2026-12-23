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
/// The message field of a session (port of WorkbenchComposer.swift) over Core's
/// <see cref="ComposerSessionState"/>, which keeps the draft per session, the slash and mention
/// menus, prompt history, attachments, notices and sending. One row: attach, a growing field,
/// then Stop (while a turn runs) and Send (when there is something to send); the model, effort and
/// permission pickers sit under it. Mention chips read as <c>@label</c> tokens in the field.
/// </summary>
public sealed class ConversationComposerView : UserControl
{
    private const double MaxFieldHeight = 220;

    private readonly LocalAgentStore _store;
    private readonly ComposerServices _services;
    private readonly ComposerSessionState _state;
    private readonly TextBox _box;
    private readonly Button _attach;
    private readonly Button _send;
    private readonly Button _stop;
    private readonly TextBlock _notice;
    private readonly StackPanel _attachments = new() { Orientation = Orientation.Horizontal, Spacing = 6 };
    private readonly StackPanel _options = new() { Orientation = Orientation.Horizontal, Spacing = 2 };
    private readonly Border _field;
    private readonly Popup _menuPopup = new() { IsLightDismissEnabled = false };
    private readonly StackPanel _menuRows = new();
    private readonly ScrollViewer _menuScroller;
    private readonly ComposerFieldSync _sync;
    private bool _applying;
    private bool _confirming;
    private bool _confirmingSend;

    public ConversationComposerView(LocalAgentStore store, string sessionId, ComposerCenter? center = null, ComposerServices? services = null)
    {
        _store = store;
        _services = services ?? new ComposerServices();
        Center = center ?? ComposerCenter.Shared;
        _state = Center.State(sessionId, store);
        _sync = new ComposerFieldSync(_state);
        IsTabStop = false;

        _box = new TextBox
        {
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            MaxHeight = MaxFieldHeight,
            MinHeight = 36,
            BorderThickness = new Thickness(0),
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            VerticalAlignment = VerticalAlignment.Center,
            FontFamily = D1VTypography.Text,
            FontSize = D1VTypography.Body,
            Padding = new Thickness(4, 8, 4, 8),
            IsSpellCheckEnabled = true,
        };
        ScrollViewer.SetVerticalScrollBarVisibility(_box, ScrollBarVisibility.Auto);
        // The rounded field is the box the user sees: no second box inside it on hover or focus.
        _box.Resources["TextControlBorderThemeThicknessFocused"] = new Thickness(0);
        foreach (var key in new[] { "TextControlBackgroundPointerOver", "TextControlBackgroundFocused", "TextControlBorderBrushPointerOver", "TextControlBorderBrushFocused" })
            _box.Resources[key] = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        AutomationProperties.SetName(_box, ConversationStrings.Get("MessageField"));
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

        _attach = IconButton(Glyph.Attach, ConversationStrings.Get("Attach"));
        _attach.Click += (_, _) => AsyncHandler.Run(() => Guarded(PickFilesAsync));
        _send = IconButton(Glyph.Up, ConversationStrings.Get("Send"));
        _send.Click += (_, _) => Route(ComposerKeyRouter.Send(_state), queued: false);
        _stop = IconButton(Glyph.Stop, ConversationStrings.Get("Stop"));
        _stop.Click += (_, _) => _state.Host.Interrupt(_state.SessionId);

        var row = new Grid { ColumnSpacing = 4, Padding = new Thickness(6, 4, 6, 4) };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Add(row, _attach, 0);
        Add(row, _box, 1);
        Add(row, _send, 2);
        Add(row, _stop, 3);
        _attach.VerticalAlignment = _send.VerticalAlignment = _stop.VerticalAlignment = VerticalAlignment.Bottom;

        var inner = new StackPanel { Spacing = 0 };
        _attachments.Margin = new Thickness(12, 10, 12, 0);
        inner.Children.Add(_attachments);
        inner.Children.Add(row);
        _field = new Border { Child = inner, CornerRadius = new CornerRadius(14), BorderThickness = new Thickness(1) };

        _notice = new TextBlock { TextWrapping = TextWrapping.Wrap, FontFamily = D1VTypography.Text, FontSize = D1VTypography.Caption, Margin = new Thickness(6, 0, 6, 6) };
        AutomationProperties.SetLiveSetting(_notice, AutomationLiveSetting.Polite);
        _options.Margin = new Thickness(4, 4, 0, 0);

        var column = new StackPanel { MaxWidth = ConversationTranscriptView.ContentWidth, Padding = new Thickness(20, 4, 20, 12) };
        column.Children.Add(new AgentSignInPrompt(store, () => _state.Session));
        column.Children.Add(_notice);
        column.Children.Add(_field);
        column.Children.Add(_options);
        Content = column;

        _menuScroller = new ScrollViewer { Content = _menuRows, MaxHeight = 320, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        _menuPopup.Child = new Border { Child = _menuScroller, CornerRadius = new CornerRadius(10), BorderThickness = new Thickness(1), Padding = new Thickness(4) };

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
        _state.DropTargeted = true;
    }

    private async void OnDrop(object sender, DragEventArgs e)
    {
        _state.DropTargeted = false;
        if (_services.Drop is not { } drop) return;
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
        _attachments.Visibility = _state.Attachments.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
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
            var detail = item.Detail is { Length: > 0 } d ? UI.Text(d, D1VTypography.Caption, p.SecondaryText) : null;
            if (detail is not null) detail.TextTrimming = TextTrimming.CharacterEllipsis;
            var hint = item.Hint is { Length: > 0 } h ? UI.Text(h, D1VTypography.Caption, p.TertiaryText) : null;
            var check = item.IsCurrent ? UI.Icon(Glyph.Check, 12, p.Accent) : null;
            var free = item.IsFree ? UI.Text(ViewStrings.T("Free"), D1VTypography.Caption, p.Accent) : null;
            var content = UI.Columns("auto,*,auto,auto,auto", 8, UI.Icon(MenuGlyph(item.SystemImage), 13, p.SecondaryText), UI.Column(1, titleText, detail), free, hint, check);
            var button = new Button
            {
                Content = content,
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(10, 6, 10, 6),
                CornerRadius = new CornerRadius(6),
                BorderThickness = new Thickness(0),
                IsEnabled = item.IsEnabled,
                IsTabStop = false,
                MinWidth = 380,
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
            _menuRows.Children.Add(new Border { Padding = new Thickness(10, 6, 10, 6), Child = UI.Text(footer, D1VTypography.Caption, p.SecondaryText, wrap: true) });
        if (_menuPopup.Child is Border border)
        {
            border.Background = p.Surface;
            border.BorderBrush = p.Divider;
        }
        if (XamlRoot is null) return;
        _menuPopup.XamlRoot = XamlRoot;
        _menuPopup.PlacementTarget = _field;
        _menuPopup.DesiredPlacement = PopupPlacementMode.TopEdgeAlignedLeft;
        _menuPopup.IsOpen = true;
        selected?.StartBringIntoView(new BringIntoViewOptions { AnimationDesired = false });
    }

    private static TextBlock SectionHeader(string text, D1VPalette p)
    {
        var header = UI.Text(text, D1VTypography.SectionLabel, p.TertiaryText, D1VTypography.Medium);
        header.Margin = new Thickness(10, 6, 10, 2);
        return header;
    }

    /// <summary>Segoe Fluent glyphs for the SF Symbol names Core's menu rows carry.</summary>
    private static string MenuGlyph(string symbol) => symbol switch
    {
        "folder" => Glyph.Folder,
        "doc" or "doc.text" => Glyph.Document,
        "bubble.left.and.bubble.right" => Glyph.Chat,
        "cpu" or "brain" => Glyph.Lightbulb,
        "gauge" or "gauge.medium" => Glyph.Filter,
        "lock" or "lock.shield" or "hand.raised" => Glyph.Permissions,
        "exclamationmark.shield" => Glyph.Warning,
        "arrow.branch" => Glyph.Branch,
        "trash" or "archivebox" => Glyph.Archive,
        "arrow.down.right.and.arrow.up.left" => Glyph.Compress,
        "terminal" => Glyph.Terminal,
        _ => Glyph.Code,
    };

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
                if (_state.ConfirmingBypass) _ = ConfirmBypassAsync();
                break;
            case nameof(ComposerSessionState.DropTargeted):
                _field.BorderBrush = _state.DropTargeted ? p.Accent : p.Divider;
                break;
        }
    }

    private void OnStoreChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(LocalAgentStore.Sessions) or nameof(LocalAgentStore.Connection) or nameof(LocalAgentStore.ModelCatalogs))
        {
            var p = D1VPalette.For(ActualTheme);
            ApplyButtons(p);
            ApplyOptions(p);
        }
    }

    private void ApplyAll()
    {
        var p = D1VPalette.For(ActualTheme);
        _field.Background = p.Surface;
        _field.BorderBrush = _state.DropTargeted ? p.Accent : p.Divider;
        _box.Foreground = p.Text;
        ApplyText(force: true);
        ApplyAttachments(p);
        ApplyButtons(p);
        ApplyOptions(p);
        ApplyNotice(p);
        ApplyMenu(p);
    }

    private void ApplyButtons(D1VPalette p)
    {
        var running = _state.IsTurnRunning;
        var hasContent = !_state.IsEmpty || _state.Attachments.Count > 0;
        var (showsStop, showsSend) = ComposerKeyRouter.TrailingButtons(running, hasContent);
        _stop.Visibility = showsStop ? Visibility.Visible : Visibility.Collapsed;
        _send.Visibility = showsSend ? Visibility.Visible : Visibility.Collapsed;
        _send.IsEnabled = _state.CanSend;
        UI.StyleButton(_send, _state.CanSend ? p.Accent : p.Fill, p.Accent, p.Accent, _state.CanSend ? p.OnAccent : p.TertiaryText);
        UI.StyleButton(_stop, p.Text, p.SecondaryText, p.SecondaryText, p.Page);
        UI.StyleButton(_attach, p.Transparent, p.Hover, p.Pressed, p.SecondaryText, p.Text);
        _box.PlaceholderText = ComposerKeyRouter.Placeholder(running);
        _attach.IsEnabled = _state.CanAddAttachments;
    }

    private void ApplyOptions(D1VPalette p)
    {
        _options.Children.Clear();
        if (_state.Session is not { } session) return;
        var model = session.Model.Length > 0 ? session.Model : L.T("Default");
        _options.Children.Add(OptionButton(model, Glyph.Lightbulb, ConversationStrings.Get("Model"), ComposerMenuMode.Model, p));
        _options.Children.Add(OptionButton(session.Effort?.Title() ?? LocalEffort.Medium.Title(), Glyph.Filter, ConversationStrings.Get("Effort"), ComposerMenuMode.Effort, p));
        _options.Children.Add(OptionButton(ComposerOptions.PresetTitle(session.Preset), session.Preset == LocalPermissionPreset.FullAccess ? Glyph.Warning : Glyph.Permissions,
            ConversationStrings.Get("Permissions"), ComposerMenuMode.Mode, p,
            session.Preset == LocalPermissionPreset.FullAccess ? p.Waiting : null));
    }

    private Button OptionButton(string title, string glyph, string name, ComposerMenuMode mode, D1VPalette p, Brush? tint = null)
    {
        var button = UI.Ghost(UI.Row(5, UI.Icon(glyph, 11, tint ?? p.SecondaryText), UI.Text(title, D1VTypography.Caption, tint ?? p.SecondaryText),
            UI.Icon(Glyph.ChevronDown, 8, p.TertiaryText)), p, (sender, _) =>
        {
            if (mode == ComposerMenuMode.Model && sender is Button anchor && _state.Session is { } session && _state.CurrentCatalog is { } catalog)
            {
                var state = _state;
                ModelBrowser.Create(catalog, session.Provider, session.Model, (m, pr) =>
                {
                    if (state != _state || state.Session?.Id != session.Id) return;
                    state.PickModel(m, pr);
                    FocusField();
                }, agents: AgentUsageCenter.For(_store)).ShowAt(anchor);
                return;
            }
            _state.ShowOptionList(mode);
            FocusField();
        }, minHeight: 28);
        AutomationProperties.SetName(button, name + ": " + title);
        ToolTipService.SetToolTip(button, name);
        return button;
    }

    private void ApplyNotice(D1VPalette p)
    {
        if (_state.Error is { Length: > 0 } error)
        {
            _notice.Text = error;
            _notice.Foreground = p.Failure;
            _notice.Visibility = Visibility.Visible;
            AutomationProperties.SetLiveSetting(_notice, AutomationLiveSetting.Assertive);
        }
        else if (_state.Notice is { } notice)
        {
            _notice.Text = notice.Text;
            _notice.Foreground = p.SecondaryText;
            _notice.Visibility = Visibility.Visible;
            AutomationProperties.SetLiveSetting(_notice, AutomationLiveSetting.Polite);
        }
        else _notice.Visibility = Visibility.Collapsed;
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
        ActionTooltip.Attach(button, name);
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
