using D1V.Controls.Markdown;
using D1V.Controls.Text;
using D1V.Controls.Theme;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Xaml.Shapes;
using Windows.System;

namespace D1V.Controls;

/// <summary>
/// The user's message: a right-aligned bubble with its attachments above it, and under it an
/// action bar with the time and Fork / Rewind / Edit / Copy. Edit turns the bubble into an
/// <see cref="InlineMessageEditor"/> in place.
/// </summary>
public sealed class UserMessageBubble : D1VControl
{
    public static readonly DependencyProperty TextProperty = Register<UserMessageBubble, string>(nameof(Text), "");
    public static readonly DependencyProperty AttachmentsProperty = Register<UserMessageBubble, IReadOnlyList<AttachmentChipData>?>(nameof(Attachments));
    public static readonly DependencyProperty CaptionProperty = Register<UserMessageBubble, string?>(nameof(Caption));
    public static readonly DependencyProperty TimestampProperty = Register<UserMessageBubble, DateTimeOffset?>(nameof(Timestamp));
    public static readonly DependencyProperty IsAgentWorkingProperty = Register<UserMessageBubble, bool>(nameof(IsAgentWorking), false);
    public static readonly DependencyProperty ShowsActionsProperty = Register<UserMessageBubble, bool>(nameof(ShowsActions), true);
    public static readonly DependencyProperty TypedCommandProperty = Register<UserMessageBubble, string?>(nameof(TypedCommand));

    private bool _editing;
    private TurnActionBar? _bar;

    public string Text { get => (string)GetValue(TextProperty); set => SetValue(TextProperty, value); }
    public IReadOnlyList<AttachmentChipData>? Attachments { get => (IReadOnlyList<AttachmentChipData>?)GetValue(AttachmentsProperty); set => SetValue(AttachmentsProperty, value); }
    /// <summary>A note above the bubble, e.g. "From your phone or the web".</summary>
    public string? Caption { get => (string?)GetValue(CaptionProperty); set => SetValue(CaptionProperty, value); }
    public DateTimeOffset? Timestamp { get => (DateTimeOffset?)GetValue(TimestampProperty); set => SetValue(TimestampProperty, value); }
    /// <summary>While the agent works, fork, rewind and edit are unavailable (their captions say why).</summary>
    public bool IsAgentWorking { get => (bool)GetValue(IsAgentWorkingProperty); set => SetValue(IsAgentWorkingProperty, value); }
    public bool ShowsActions { get => (bool)GetValue(ShowsActionsProperty); set => SetValue(ShowsActionsProperty, value); }
    /// <summary>The custom command the user typed when <see cref="Text"/> is what it expanded to; shown instead, with the expansion as tooltip.</summary>
    public string? TypedCommand { get => (string?)GetValue(TypedCommandProperty); set => SetValue(TypedCommandProperty, value); }

    public event EventHandler? ForkRequested;
    public event EventHandler? RewindRequested;
    /// <summary>The edited text was saved (the host sends it and restarts from here).</summary>
    public event EventHandler<TextEventArgs>? EditSaved;

    /// <summary>Clock for relative times (the gallery freezes it).</summary>
    public static Func<DateTimeOffset> Now { get; set; } = () => DateTimeOffset.Now;

    public bool IsEditing => _editing;

    /// <summary>Opens the inline editor (as the Edit action does).</summary>
    public void BeginEdit()
    {
        _editing = true;
        ActionTooltip.Hide();
        Rebuild();
    }

    protected override UIElement Build()
    {
        var p = Palette;
        var column = new StackPanel { Spacing = 3, HorizontalAlignment = HorizontalAlignment.Stretch, Margin = new Thickness(60, 0, 0, 0) };
        if (_editing)
        {
            var editor = new InlineMessageEditor { Text = Text, Attachments = Attachments };
            editor.Saved += (_, e) =>
            {
                _editing = false;
                Rebuild();
                EditSaved?.Invoke(this, e);
            };
            editor.Canceled += (_, _) =>
            {
                _editing = false;
                Rebuild();
            };
            column.Children.Add(editor);
            editor.Loaded += (_, _) => editor.FocusEditor();
            return column;
        }

        if (!string.IsNullOrEmpty(Caption))
        {
            var caption = UI.Text(Caption!, D1VTypography.Caption, p.TertiaryText);
            caption.HorizontalAlignment = HorizontalAlignment.Right;
            column.Children.Add(caption);
        }
        if (Attachments is { Count: > 0 } attachments)
            column.Children.Add(AttachmentViews.Row(attachments, p, alignEnd: true));
        var shown = TypedCommand ?? Text ?? "";
        if (shown.Length > 0)
        {
            var text = new TextBlock
            {
                Text = shown,
                FontFamily = D1VTypography.Text,
                FontSize = D1VTypography.Body,
                Foreground = p.Text,
                TextWrapping = TextWrapping.Wrap,
                IsTextSelectionEnabled = true,
                LineHeight = D1VTypography.LineHeight(D1VTypography.Body),
                LineStackingStrategy = LineStackingStrategy.MaxHeight,
                SelectionHighlightColor = p.Accent,
            };
            var bubble = new Border
            {
                Child = text,
                Background = p.Fill,
                CornerRadius = new CornerRadius(12),
                Padding = new Thickness(14, 9, 14, 10),
                HorizontalAlignment = HorizontalAlignment.Right,
            };
            if (TypedCommand is not null) ToolTipService.SetToolTip(bubble, Text);
            AutomationProperties.SetName(bubble, Strings.Get("You") + ": " + shown);
            column.Children.Add(bubble);
        }
        if (ShowsActions)
        {
            var working = IsAgentWorking;
            _bar = new TurnActionBar
            {
                CaptionFirst = true,
                Caption = Timestamp is { } time ? DurationFormat.Relative(time, Now(), Strings.Get) : null,
                HorizontalAlignment = HorizontalAlignment.Right,
                Actions =
                [
                    new TurnAction("fork", "fork", Strings.Get("ForkFromHere"), Strings.Get(working ? "ForkUnavailable" : "ForkDetail"), !working),
                    new TurnAction("rewind", Glyph.Undo, Strings.Get("Rewind"), Strings.Get(working ? "RewindUnavailable" : "RewindDetail"), !working),
                    new TurnAction("edit", Glyph.Edit, Strings.Get("Edit"), Strings.Get(working ? "EditUnavailable" : "EditDetail"), !working),
                    new TurnAction("copy", Glyph.Copy, Strings.Get("Copy")),
                ],
            };
            var bar = _bar;
            bar.ActionInvoked += (_, e) =>
            {
                switch (e.Id)
                {
                    case "fork": ForkRequested?.Invoke(this, EventArgs.Empty); break;
                    case "rewind": RewindRequested?.Invoke(this, EventArgs.Empty); break;
                    case "edit": BeginEdit(); break;
                    case "copy":
                        UI.CopyText(Text ?? "");
                        bar.Flash("copy");
                        break;
                }
            };
            bar.TrackHover(column);
            column.Children.Add(bar);
        }
        return column;
    }
}

/// <summary>
/// Editing a sent message in place: a growing text box in the bubble's place, and Save / Cancel.
/// Esc cancels, Ctrl+Enter saves (Enter inserts a line break, as in the Mac app's editor).
/// </summary>
public sealed class InlineMessageEditor : D1VControl
{
    public static readonly DependencyProperty TextProperty = Register<InlineMessageEditor, string>(nameof(Text), "");
    public static readonly DependencyProperty AttachmentsProperty = Register<InlineMessageEditor, IReadOnlyList<AttachmentChipData>?>(nameof(Attachments));
    public static readonly DependencyProperty ErrorProperty = Register<InlineMessageEditor, string?>(nameof(Error));

    private TextBox? _box;

    public string Text { get => (string)GetValue(TextProperty); set => SetValue(TextProperty, value); }
    public IReadOnlyList<AttachmentChipData>? Attachments { get => (IReadOnlyList<AttachmentChipData>?)GetValue(AttachmentsProperty); set => SetValue(AttachmentsProperty, value); }
    public string? Error { get => (string?)GetValue(ErrorProperty); set => SetValue(ErrorProperty, value); }

    public event EventHandler<TextEventArgs>? Saved;
    public event EventHandler? Canceled;

    public void FocusEditor()
    {
        _box?.Focus(FocusState.Programmatic);
        if (_box is not null) _box.SelectionStart = _box.Text.Length;
    }

    protected override UIElement Build()
    {
        var p = Palette;
        var column = new StackPanel { Spacing = 6 };
        if (Attachments is { Count: > 0 } attachments) column.Children.Add(AttachmentViews.Row(attachments, p, alignEnd: true));
        _box = new TextBox
        {
            Text = Text ?? "",
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            FontSize = D1VTypography.Body,
            FontFamily = D1VTypography.Text,
            MinHeight = 40,
            MaxHeight = 260,
            Padding = new Thickness(10, 8, 10, 8),
            CornerRadius = new CornerRadius(12),
        };
        ScrollViewer.SetVerticalScrollBarVisibility(_box, ScrollBarVisibility.Auto);
        _box.Resources["TextControlBackground"] = p.Fill;
        _box.Resources["TextControlBackgroundPointerOver"] = p.Fill;
        _box.Resources["TextControlBackgroundFocused"] = p.Fill;
        _box.Resources["TextControlBorderBrush"] = p.Accent;
        _box.Resources["TextControlBorderBrushPointerOver"] = p.Accent;
        _box.Resources["TextControlBorderBrushFocused"] = p.Accent;
        _box.Resources["TextControlForeground"] = p.Text;
        _box.Resources["TextControlForegroundFocused"] = p.Text;
        AutomationProperties.SetName(_box, Strings.Get("EditMessage"));
        var box = _box;
        var save = UI.Filled(Strings.Get("Save"), p, (_, _) => Save());
        save.IsEnabled = !string.IsNullOrWhiteSpace(Text) || Attachments is { Count: > 0 };
        box.TextChanged += (_, _) => save.IsEnabled = !string.IsNullOrWhiteSpace(box.Text) || Attachments is { Count: > 0 };
        box.KeyDown += (_, e) =>
        {
            if (e.Key == VirtualKey.Escape)
            {
                e.Handled = true;
                Canceled?.Invoke(this, EventArgs.Empty);
            }
        };
        var accelerator = new KeyboardAccelerator { Key = VirtualKey.Enter, Modifiers = VirtualKeyModifiers.Control };
        accelerator.Invoked += (_, e) =>
        {
            e.Handled = true;
            if (save.IsEnabled) Save();
        };
        box.KeyboardAccelerators.Add(accelerator);
        box.KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
        column.Children.Add(box);
        if (!string.IsNullOrEmpty(Error)) column.Children.Add(UI.Text(Error!, D1VTypography.Caption, p.Failure, wrap: true));
        var hint = UI.Text(Strings.Get("EditDetail"), D1VTypography.Caption, p.TertiaryText, wrap: true, maxLines: 2);
        var cancel = UI.Outline(Strings.Get("Cancel"), p, (_, _) => Canceled?.Invoke(this, EventArgs.Empty));
        ToolTipService.SetToolTip(cancel, "Esc");
        ToolTipService.SetToolTip(save, "Ctrl+Enter");
        column.Children.Add(UI.Columns("*,auto,auto", 8, hint, cancel, save));
        return column;
    }

    private void Save()
    {
        if (_box is null) return;
        Saved?.Invoke(this, new TextEventArgs(_box.Text));
    }
}

/// <summary>
/// A message that is not sent yet: dimmed text in a dashed bubble, "Queued" or "Sending…" above
/// it, and Send now / Cancel and edit / Copy under it.
/// </summary>
public sealed class PendingMessageBubble : D1VControl
{
    public static readonly DependencyProperty TextProperty = Register<PendingMessageBubble, string>(nameof(Text), "");
    public static readonly DependencyProperty AttachmentsProperty = Register<PendingMessageBubble, IReadOnlyList<AttachmentChipData>?>(nameof(Attachments));
    public static readonly DependencyProperty CanSendNowProperty = Register<PendingMessageBubble, bool>(nameof(CanSendNow), true);

    public string Text { get => (string)GetValue(TextProperty); set => SetValue(TextProperty, value); }
    private PendingDelivery _delivery = PendingDelivery.Queue;
    /// <summary>Queued until the turn ends, or being steered into the running turn.</summary>
    public PendingDelivery Delivery { get => _delivery; set { _delivery = value; Invalidate(); } }
    public IReadOnlyList<AttachmentChipData>? Attachments { get => (IReadOnlyList<AttachmentChipData>?)GetValue(AttachmentsProperty); set => SetValue(AttachmentsProperty, value); }
    /// <summary>"Send now" shows for a queued message while the agent works.</summary>
    public bool CanSendNow { get => (bool)GetValue(CanSendNowProperty); set => SetValue(CanSendNowProperty, value); }

    public event EventHandler? SendNowRequested;
    public event EventHandler? CancelAndEditRequested;

    protected override UIElement Build()
    {
        var p = Palette;
        var column = new StackPanel { Spacing = 4, Margin = new Thickness(60, 0, 0, 0) };
        AutomationProperties.SetName(column, Strings.Get("NotSentYet"));
        var steer = Delivery == PendingDelivery.Steer;
        var caption = UI.Row(4, UI.Icon(steer ? Glyph.Upload : Glyph.Clock, 10, p.TertiaryText),
                             UI.Text(Strings.Get(steer ? "Sending" : "Queued"), D1VTypography.Caption, p.TertiaryText));
        caption.HorizontalAlignment = HorizontalAlignment.Right;
        column.Children.Add(caption);
        if (Attachments is { Count: > 0 } attachments)
        {
            var row = AttachmentViews.Row(attachments, p, alignEnd: true);
            row.Opacity = 0.7;
            column.Children.Add(row);
        }
        if (!string.IsNullOrEmpty(Text))
        {
            var text = new TextBlock
            {
                Text = Text,
                FontFamily = D1VTypography.Text,
                FontSize = D1VTypography.Body,
                Foreground = p.SecondaryText,
                TextWrapping = TextWrapping.Wrap,
                IsTextSelectionEnabled = true,
                LineHeight = D1VTypography.LineHeight(D1VTypography.Body),
                LineStackingStrategy = LineStackingStrategy.MaxHeight,
                Margin = new Thickness(14, 9, 14, 10),
            };
            var dashes = new Rectangle
            {
                RadiusX = 12,
                RadiusY = 12,
                Stroke = p.Divider,
                StrokeThickness = 1,
                StrokeDashArray = new DoubleCollection { 4, 3 },
                Fill = new SolidColorBrush(Windows.UI.Color.FromArgb((byte)(p.Fill.Color.A * 0.55), p.Fill.Color.R, p.Fill.Color.G, p.Fill.Color.B)),
            };
            if (p.IsHighContrast) dashes.Stroke = p.Text;
            var bubble = new Grid { HorizontalAlignment = HorizontalAlignment.Right };
            bubble.Children.Add(dashes);
            bubble.Children.Add(text);
            column.Children.Add(bubble);
        }
        var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 0, -6, 0) };
        if (Delivery == PendingDelivery.Queue && CanSendNow)
        {
            var sendNow = UI.Outline(Strings.Get("SendNow"), p, (_, _) => SendNowRequested?.Invoke(this, EventArgs.Empty));
            sendNow.MinHeight = 28;
            sendNow.Padding = new Thickness(8, 3, 8, 4);
            ActionTooltip.Attach(sendNow, Strings.Get("SendNow"), Strings.Get("SendNowDetail"));
            actions.Children.Add(sendNow);
        }
        var bar = new TurnActionBar
        {
            IsPinned = true,
            Actions =
            [
                new TurnAction("cancelEdit", Glyph.Undo, Strings.Get("CancelAndEdit"), Strings.Get("CancelAndEditDetail")),
                new TurnAction("copy", Glyph.Copy, Strings.Get("Copy")),
            ],
        };
        bar.ActionInvoked += (_, e) =>
        {
            if (e.Id == "copy")
            {
                UI.CopyText(Text ?? "");
                bar.Flash("copy");
            }
            else CancelAndEditRequested?.Invoke(this, EventArgs.Empty);
        };
        actions.Children.Add(bar);
        column.Children.Add(actions);
        return column;
    }
}

/// <summary>Attachment chips and image thumbnails shared by messages and the composer.</summary>
internal static class AttachmentViews
{
    public static WrapPanel Row(IReadOnlyList<AttachmentChipData> attachments, D1VPalette p, bool alignEnd, Action<AttachmentChipData>? remove = null)
    {
        var panel = new WrapPanel { AlignEnd = alignEnd, HorizontalAlignment = alignEnd ? HorizontalAlignment.Right : HorizontalAlignment.Left };
        foreach (var attachment in attachments) panel.Children.Add(Chip(attachment, p, remove));
        return panel;
    }

    public static string GlyphFor(AttachmentKind kind) => kind switch
    {
        AttachmentKind.Image => Glyph.Picture,
        AttachmentKind.Folder => Glyph.Folder,
        AttachmentKind.PastedText => Glyph.Page,
        AttachmentKind.Mention => Glyph.Link,
        _ => Glyph.Document,
    };

    public static FrameworkElement Chip(AttachmentChipData attachment, D1VPalette p, Action<AttachmentChipData>? remove)
    {
        FrameworkElement body;
        if (attachment.Kind == AttachmentKind.Image && attachment.ThumbnailPath is { } path && File.Exists(path))
        {
            var image = new Image
            {
                Source = new BitmapImage(new Uri(path)) { DecodePixelWidth = 128 },
                Stretch = Stretch.UniformToFill,
                Width = 56,
                Height = 56,
            };
            body = new Border { Child = image, CornerRadius = new CornerRadius(8), BorderBrush = p.Divider, BorderThickness = new Thickness(1) };
            AutomationProperties.SetName(body, Strings.Format("Image", attachment.Name));
        }
        else
        {
            var row = UI.Row(6, UI.Icon(GlyphFor(attachment.Kind), 12, attachment.Error is null ? p.SecondaryText : p.Failure),
                             UI.Text(attachment.Name, D1VTypography.Caption, p.Text));
            ((TextBlock)row.Children[1]).MaxWidth = 220;
            ((TextBlock)row.Children[1]).TextTrimming = TextTrimming.CharacterEllipsis;
            if (attachment.IsPreparing) row.Children.Add(UI.Text(Strings.Get("Loading"), 11, p.TertiaryText));
            body = new Border
            {
                Child = row,
                Padding = new Thickness(8, 5, remove is null ? 9 : 4, 5),
                CornerRadius = new CornerRadius(6),
                Background = p.Fill,
                BorderBrush = attachment.Error is null ? p.Divider : p.Failure,
                BorderThickness = new Thickness(1),
                MinHeight = 30,
            };
            AutomationProperties.SetName(body, attachment.Kind == AttachmentKind.Mention ? Strings.Format("Mentions", attachment.Name) : Strings.Format("Attachment", attachment.Name));
            if (attachment.Detail is not null || attachment.Error is not null) ToolTipService.SetToolTip(body, attachment.Error ?? attachment.Detail);
        }
        if (remove is null) return body;

        var close = UI.Ghost(UI.Icon(Glyph.Close, 9, p.SecondaryText), p, (_, _) => remove(attachment), Strings.Format("RemoveAttachment", attachment.Name), minHeight: 24);
        close.Width = 24;
        close.Height = 24;
        close.Padding = new Thickness(0);
        if (body is Border { Child: StackPanel chipRow })
        {
            chipRow.Children.Add(close);
            return body;
        }
        // Thumbnails: the remove button sits on the corner.
        close.Background = p.Surface;
        close.CornerRadius = new CornerRadius(12);
        close.HorizontalAlignment = HorizontalAlignment.Right;
        close.VerticalAlignment = VerticalAlignment.Top;
        close.Margin = new Thickness(0, -6, -6, 0);
        var grid = new Grid();
        grid.Children.Add(body);
        grid.Children.Add(close);
        return grid;
    }
}
