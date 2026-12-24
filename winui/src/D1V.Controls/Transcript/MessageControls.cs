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
        {
            var sent = AttachmentViews.Row(attachments, p, alignEnd: true);
            // With the column's spacing: the Mac's gap between what was attached and what was said.
            sent.Margin = new Thickness(0, 0, 0, 3);
            column.Children.Add(sent);
        }
        var shown = TypedCommand ?? Text ?? "";
        if (shown.Length > 0)
        {
            var text = new TextBlock
            {
                Text = shown,
                FontFamily = D1VTypography.TextFor(shown),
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

/// <summary>The attachments of a sent message: image thumbnails and file pills.</summary>
internal static class AttachmentViews
{
    /// <summary>A sent message's attachments: the pictures on one line, then files and mentions, as on the Mac.</summary>
    public static FrameworkElement Row(IReadOnlyList<AttachmentChipData> attachments, D1VPalette p, bool alignEnd)
    {
        var column = new StackPanel { Spacing = 6 };
        foreach (var pictures in new[] { true, false })
        {
            var group = attachments.Where(a => (a.Kind == AttachmentKind.Image) == pictures).ToList();
            if (group.Count == 0) continue;
            var panel = new WrapPanel
            {
                AlignEnd = alignEnd, HorizontalSpacing = 6, VerticalSpacing = 6,
                HorizontalAlignment = alignEnd ? HorizontalAlignment.Right : HorizontalAlignment.Left,
            };
            foreach (var attachment in group) panel.Children.Add(Sent(attachment, p));
            column.Children.Add(panel);
        }
        return column;
    }

    /// <summary>A sent attachment: a larger thumbnail or a tinted pill; a click opens the file.</summary>
    private static FrameworkElement Sent(AttachmentChipData attachment, D1VPalette p)
    {
        var path = LocalFile(attachment);
        FrameworkElement body;
        string name;
        var radius = new CornerRadius(8);
        if (attachment.Kind == AttachmentKind.Image && Thumbnail(attachment, 72) is { } image)
        {
            body = new Border { Child = image, CornerRadius = radius, Background = p.Fill, BorderBrush = p.Divider, BorderThickness = new Thickness(1) };
            name = Strings.Format("Image", attachment.Name);
        }
        else
        {
            var tint = p.IsHighContrast ? p.Text : p.Link;
            var label = UI.Text(attachment.Name, D1VTypography.Caption, tint);
            label.MaxWidth = 220;
            label.TextTrimming = TextTrimming.CharacterEllipsis;
            radius = new CornerRadius(12);
            body = new Border
            {
                Child = UI.Row(5, UI.Icon(GlyphFor(attachment.Kind), 11, attachment.Error is null ? tint : p.Failure), label),
                Padding = new Thickness(9, 3, 10, 3),
                MinHeight = 24,
                CornerRadius = radius,
                Background = p.IsHighContrast ? p.Page : ToolCallRow.Translucent(p.Link, 0.12),
                BorderBrush = p.IsHighContrast ? p.Divider : null,
                BorderThickness = new Thickness(p.IsHighContrast ? 1 : 0),
            };
            name = attachment.Kind == AttachmentKind.Mention ? Strings.Format("Mentions", attachment.Name) : Strings.Format("Attachment", attachment.Name);
        }
        var tip = attachment.Error ?? attachment.Detail ?? path ?? attachment.Name;
        if (path is null)
        {
            AutomationProperties.SetName(body, name);
            ToolTipService.SetToolTip(body, tip);
            return body;
        }
        var button = new Button { Content = body, Padding = new Thickness(0), MinHeight = 0, MinWidth = 0, BorderThickness = new Thickness(0), CornerRadius = radius };
        UI.StyleButton(button, p.Transparent, p.Hover, p.Pressed, p.Text);
        button.Click += (_, _) => Open(path);
        AutomationProperties.SetName(button, name);
        ToolTipService.SetToolTip(button, tip);
        return button;
    }

    private static Image? Thumbnail(AttachmentChipData attachment, int size) =>
        attachment.ThumbnailPath is { } path && File.Exists(path)
            ? new Image
            {
                // Twice the size for scaled screens.
                Source = new BitmapImage(new Uri(path)) { DecodePixelHeight = size * 2 },
                Stretch = Stretch.UniformToFill,
                Width = size,
                Height = size,
            }
            : null;

    // The file on this PC behind an attachment; null for one that is elsewhere or gone.
    private static string? LocalFile(AttachmentChipData attachment)
    {
        var path = attachment.ThumbnailPath ?? attachment.Id;
        return System.IO.Path.IsPathFullyQualified(path) && !path.StartsWith(@"\\", StringComparison.Ordinal) && File.Exists(path) ? path : null;
    }

    private static void Open(string path)
    {
        try
        {
            var start = AttachmentOpen.OpensDirectly(path)
                ? new System.Diagnostics.ProcessStartInfo(path) { UseShellExecute = true }
                : new System.Diagnostics.ProcessStartInfo("explorer.exe", "/select,\"" + path + "\"") { UseShellExecute = true };
            System.Diagnostics.Process.Start(start);
        }
        catch (Exception error) { AsyncHandler.Report(error); }
    }

    public static string GlyphFor(AttachmentKind kind) => kind switch
    {
        AttachmentKind.Image => Glyph.Picture,
        AttachmentKind.Folder => Glyph.Folder,
        AttachmentKind.PastedText => Glyph.Page,
        AttachmentKind.Mention => Glyph.Link,
        _ => Glyph.Document,
    };
}
