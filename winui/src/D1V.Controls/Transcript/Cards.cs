using D1V.Controls.Diff;
using D1V.Controls.Markdown;
using D1V.Controls.Theme;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace D1V.Controls;

/// <summary>
/// A tool call waiting for permission: summary, tool chip, subject, the diff (compact), and
/// Allow Once / Always Allow / Reject / Reject with Note…. The note field opens in place; Ctrl+Enter
/// rejects with the note, Esc closes it. Once decided, the buttons give way to the decision.
/// Allow Once is the default button (Enter) while the note field is closed.
/// </summary>
public sealed class ApprovalCard : D1VControl
{
    public static readonly DependencyProperty ApprovalProperty = Register<ApprovalCard, IApprovalData?>(nameof(Approval));

    private bool _composingNote;
    private string _note = "";

    public IApprovalData? Approval { get => (IApprovalData?)GetValue(ApprovalProperty); set => SetValue(ApprovalProperty, value); }

    public event EventHandler<ApprovalDecidedEventArgs>? Decided;

    private string? Feedback => string.IsNullOrWhiteSpace(_note) ? null : _note.Trim();

    protected override UIElement Build()
    {
        var p = Palette;
        var approval = Approval;
        var column = new StackPanel { Spacing = 10 };
        if (approval is null) return column;
        var pending = approval.Decision is null;

        var header = UI.Columns("auto,*,auto", 8,
            UI.Icon(pending ? Glyph.Permissions : Glyph.Shield, 14, pending ? p.Waiting : p.SecondaryText),
            UI.Text(approval.Summary, D1VTypography.RowTitle, p.Text, D1VTypography.Medium, wrap: true),
            UI.Chip(approval.Tool, p.SecondaryText, p));
        column.Children.Add(header);
        var subject = UI.Text(approval.Subject, D1VTypography.Mono, p.SecondaryText, mono: true, wrap: true, selectable: true);
        column.Children.Add(subject);
        if (!string.IsNullOrEmpty(approval.Diff)) column.Children.Add(new DiffView { DiffText = approval.Diff!, IsCompact = true, MaxViewHeight = 260 });
        if (D1V.Controls.Text.ApprovalCardRules.ShowsUnsandboxedNote(approval is ApprovalData { Unsandboxed: true }, pending))
            column.Children.Add(UI.Row(6, UI.Icon(Glyph.Shield, 12, p.Waiting),
                UI.Text(Strings.Get("Unsandboxed"), D1VTypography.Caption, p.SecondaryText, wrap: true)));

        if (approval.Decision is { } decision)
        {
            var allows = decision != ApprovalDecision.Reject;
            var label = Strings.Get(decision switch
            {
                ApprovalDecision.AllowOnce => "Allowed",
                ApprovalDecision.AllowAlways => "AllowedAlways",
                _ => "Rejected",
            });
            column.Children.Add(UI.Row(6, UI.Icon(allows ? Glyph.Completed : Glyph.Error, 12, allows ? p.Success : p.Failure),
                                       UI.Text(label, D1VTypography.Caption, p.SecondaryText)));
            // The note sent with a rejection stays on the card (as on the Mac).
            if (D1V.Controls.Text.ApprovalCardRules.RejectionNote(decision == ApprovalDecision.Reject, (approval as ApprovalData)?.Feedback) is { } feedback)
                column.Children.Add(UI.Text(Strings.Format("RejectedNote", feedback), D1VTypography.Caption, p.SecondaryText, wrap: true, selectable: true));
        }
        else
        {
            column.Children.Add(Buttons(approval, p));
            if (_composingNote) column.Children.Add(NoteField(p));
        }

        var card = new Border
        {
            Child = column,
            Padding = new Thickness(12),
            Background = p.Surface,
            BorderBrush = pending ? ToolCallRow.Translucent(p.Waiting, p.IsHighContrast ? 1 : 0.6) : p.Divider,
            BorderThickness = new Thickness(pending ? 1.5 : 1),
            CornerRadius = new CornerRadius(8),
        };
        AutomationProperties.SetName(card, approval.Summary);
        AutomationProperties.SetLandmarkType(card, AutomationLandmarkType.Custom);
        AutomationProperties.SetLocalizedLandmarkType(card, Strings.Get("Permissions"));
        return card;
    }

    private FrameworkElement Buttons(IApprovalData approval, D1VPalette p)
    {
        // Wraps when the card is narrow (side chat, large text) instead of clipping the last button.
        var row = new WrapPanel { HorizontalSpacing = 8, VerticalSpacing = 8 };
        var allow = UI.Filled(Strings.Get(D1V.Controls.Text.ApprovalCardRules.AllowButtonKey(approval.Tool)), p, (_, _) => Decide(ApprovalDecision.AllowOnce, null));
        if (!_composingNote)
        {
            var enter = new KeyboardAccelerator { Key = VirtualKey.Enter, ScopeOwner = this };
            enter.Invoked += (_, e) =>
            {
                // Enter on another focused button belongs to that button.
                if (XamlRoot is not null && FocusManager.GetFocusedElement(XamlRoot) is Microsoft.UI.Xaml.Controls.Primitives.ButtonBase focused && focused != allow) return;
                e.Handled = true;
                Decide(ApprovalDecision.AllowOnce, null);
            };
            allow.KeyboardAccelerators.Add(enter);
            allow.KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
        }
        row.Children.Add(allow);
        // Unsandboxed calls (shell commands on Windows) are approved each time, never granted.
        if (D1V.Controls.Text.ApprovalCardRules.ShowsAlwaysAllow(approval.GrantPattern, approval is ApprovalData { Unsandboxed: true }) && approval.GrantPattern is { } pattern)
        {
            var always = UI.Outline(Strings.Get("AlwaysAllow"), p, (_, _) => Decide(ApprovalDecision.AllowAlways, null));
            ToolTipService.SetToolTip(always, Strings.Format("AlwaysAllowDetail", approval.Tool, pattern));
            AutomationProperties.SetHelpText(always, Strings.Format("AlwaysAllowDetail", approval.Tool, pattern));
            row.Children.Add(always);
        }
        var reject = UI.Outline(Strings.Get(Feedback is null ? "Reject" : "RejectWithNote"), p, (_, _) => Decide(ApprovalDecision.Reject, Feedback));
        var rejectDetail = Strings.Get(Feedback is null ? "RejectDetail" : "RejectWithNoteDetail");
        ToolTipService.SetToolTip(reject, rejectDetail);
        AutomationProperties.SetHelpText(reject, rejectDetail);
        row.Children.Add(reject);
        if (!_composingNote)
        {
            var note = UI.Ghost(UI.Row(5, UI.Icon(Glyph.Message, 12, p.SecondaryText), UI.Text(Strings.Get("RejectWithNoteEllipsis"), D1VTypography.Caption, p.SecondaryText)), p,
                (_, _) => { _composingNote = true; Rebuild(); }, minHeight: 32);
            ToolTipService.SetToolTip(note, Strings.Get("NotePlaceholder"));
            // Its content is an icon and text: name the button itself for screen readers.
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(note, Strings.Get("RejectWithNoteEllipsis"));
            row.Children.Add(note);
        }
        if (approval.LocalOnly)
        {
            var hint = UI.Text(Strings.Get("ConfirmOnThisPC"), D1VTypography.Caption, p.TertiaryText);
            row.Children.Add(hint);
            hint.VerticalAlignment = VerticalAlignment.Center;
            return row;
        }
        return row;
    }

    private FrameworkElement NoteField(D1VPalette p)
    {
        var box = new TextBox
        {
            Text = _note,
            PlaceholderText = Strings.Get("NotePlaceholder"),
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            MaxHeight = 120,
            FontSize = D1VTypography.Body,
        };
        AutomationProperties.SetName(box, Strings.Get("NotePlaceholder"));
        var hint = UI.Text(Strings.Get(Feedback is null ? "RejectWithoutNoteHint" : "RejectWithNoteHint"), D1VTypography.Caption, p.TertiaryText, wrap: true);
        box.TextChanged += (_, _) =>
        {
            var had = Feedback is not null;
            _note = box.Text;
            if (had != (Feedback is not null))
            {
                hint.Text = Strings.Get(Feedback is null ? "RejectWithoutNoteHint" : "RejectWithNoteHint");
                RefreshRejectLabel();
            }
        };
        box.KeyDown += (_, e) =>
        {
            if (e.Key == VirtualKey.Escape) { e.Handled = true; CancelNote(); }
        };
        var send = new KeyboardAccelerator { Key = VirtualKey.Enter, Modifiers = VirtualKeyModifiers.Control };
        send.Invoked += (_, e) => { e.Handled = true; Decide(ApprovalDecision.Reject, Feedback); };
        box.KeyboardAccelerators.Add(send);
        box.KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
        box.Loaded += (_, _) => box.Focus(FocusState.Programmatic);
        var cancel = UI.Ghost(UI.Text(Strings.Get("Cancel"), D1VTypography.Caption, p.SecondaryText), p, (_, _) => CancelNote());
        return UI.Column(4, box, UI.Columns("*,auto", 8, hint, cancel));
    }

    private void RefreshRejectLabel()
    {
        // The Reject button's label follows whether a note was typed, without rebuilding the field.
        if (Content is Border { Child: StackPanel column })
        {
            foreach (var button in UI.Descendants<Button>(column))
            {
                if (button.Content is string s && (s == Strings.Get("Reject") || s == Strings.Get("RejectWithNote")))
                    button.Content = Strings.Get(Feedback is null ? "Reject" : "RejectWithNote");
            }
        }
    }

    private void CancelNote()
    {
        _composingNote = false;
        _note = "";
        Rebuild();
    }

    private void Decide(ApprovalDecision decision, string? note) => Decided?.Invoke(this, new ApprovalDecidedEventArgs(decision, note));
}

/// <summary>
/// "Where things stand" at the end of a turn: the recap in Markdown, the question in bold and the
/// suggested replies as buttons (the first one filled).
/// </summary>
public sealed class WrapUpBox : D1VControl
{
    public static readonly DependencyProperty WrapUpProperty = Register<WrapUpBox, WrapUpData?>(nameof(WrapUp));
    public static readonly DependencyProperty ShowsActionsProperty = Register<WrapUpBox, bool>(nameof(ShowsActions), true);

    public WrapUpData? WrapUp { get => (WrapUpData?)GetValue(WrapUpProperty); set => SetValue(WrapUpProperty, value); }
    /// <summary>Quick replies only on the latest turn.</summary>
    public bool ShowsActions { get => (bool)GetValue(ShowsActionsProperty); set => SetValue(ShowsActionsProperty, value); }

    /// <summary>A quick reply was chosen; its text is the message to send.</summary>
    public event EventHandler<TextEventArgs>? ActionInvoked;

    protected override UIElement Build()
    {
        var p = Palette;
        var column = new StackPanel { Spacing = 8 };
        if (WrapUp is not { } wrapUp) return column;
        var title = UI.Row(8, UI.Icon(Glyph.Flag, 12, p.SecondaryText),
                           UI.Text(Strings.Get("WhereThingsStand"), D1VTypography.SectionLabel, p.SecondaryText, D1VTypography.Medium));
        AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level3);
        AutomationProperties.SetName(title, Strings.Get("WhereThingsStand"));
        column.Children.Add(title);
        column.Children.Add(new MarkdownView { Text = wrapUp.Recap });
        if (!string.IsNullOrEmpty(wrapUp.Ask))
            column.Children.Add(UI.Text(wrapUp.Ask!, D1VTypography.Body, p.Text, D1VTypography.SemiBold, wrap: true, selectable: true));
        if (ShowsActions && wrapUp.Actions is { Count: > 0 } actions)
        {
            var row = new WrapPanel { HorizontalSpacing = 8, VerticalSpacing = 8 };
            for (var i = 0; i < actions.Count; i++)
            {
                var text = actions[i];
                var button = i == 0 ? UI.Filled(text, p) : UI.Outline(text, p);
                button.Click += (_, _) => ActionInvoked?.Invoke(this, new TextEventArgs(text));
                row.Children.Add(button);
            }
            column.Children.Add(row);
        }
        return new Border
        {
            Child = column,
            Padding = new Thickness(12),
            Background = p.Fill,
            BorderBrush = p.IsHighContrast ? p.Divider : null,
            BorderThickness = new Thickness(p.IsHighContrast ? 1 : 0),
            CornerRadius = new CornerRadius(8),
        };
    }
}

/// <summary>
/// Quiet one-line markers in the transcript: the compaction divider ("Earlier messages summarized",
/// expandable to the summary), where a fork came from, an error, the idle notice and system notes.
/// </summary>
public sealed class TranscriptMarker : D1VControl
{
    public static readonly DependencyProperty TextProperty = Register<TranscriptMarker, string?>(nameof(Text));
    public static readonly DependencyProperty DetailProperty = Register<TranscriptMarker, string?>(nameof(Detail));

    private MarkerKind _kind = MarkerKind.Info;
    private bool _expanded;

    public MarkerKind Kind { get => _kind; set { _kind = value; Invalidate(); } }
    /// <summary>The label; defaults per kind (compaction: "Earlier messages summarized").</summary>
    public string? Text { get => (string?)GetValue(TextProperty); set => SetValue(TextProperty, value); }
    /// <summary>The compaction summary, an error's detail, or a note after a "·".</summary>
    public string? Detail { get => (string?)GetValue(DetailProperty); set => SetValue(DetailProperty, value); }

    /// <summary>For fork origins: the source session was clicked.</summary>
    public event EventHandler? Activated;

    private string? _actionText;

    /// <summary>A button after the text ("Retry"); none when null. Clicking it raises <see cref="ActionInvoked"/>.</summary>
    public string? ActionText { get => _actionText; set { if (_actionText == value) return; _actionText = value; Invalidate(); } }

    /// <summary>The <see cref="ActionText"/> button was clicked.</summary>
    public event EventHandler? ActionInvoked;

    protected override UIElement Build()
    {
        var p = Palette;
        if (Kind == MarkerKind.Compaction)
        {
            var label = UI.Row(8, UI.Icon(Glyph.Compress, 12, p.SecondaryText),
                               UI.Text(Text ?? Strings.Get("EarlierMessagesSummarized"), D1VTypography.Caption, p.SecondaryText));
            var button = UI.Ghost(label, p, (_, _) => { _expanded = !_expanded; Rebuild(); }, minHeight: 30);
            AutomationProperties.SetItemStatus(button, Strings.Get(_expanded ? "Expanded" : "Collapsed"));
            var line = UI.Columns("*,auto,*", 8, UI.Divider(p.Divider), button, UI.Divider(p.Divider));
            ((FrameworkElement)line.Children[0]).VerticalAlignment = VerticalAlignment.Center;
            ((FrameworkElement)line.Children[2]).VerticalAlignment = VerticalAlignment.Center;
            var column = UI.Column(6, line);
            if (_expanded && !string.IsNullOrEmpty(Detail))
            {
                var summary = UI.Text(Detail!, D1VTypography.Caption, p.SecondaryText, wrap: true, selectable: true);
                summary.HorizontalAlignment = HorizontalAlignment.Center;
                summary.TextAlignment = TextAlignment.Center;
                column.Children.Add(summary);
            }
            return column;
        }

        var (glyph, brush) = Kind switch
        {
            MarkerKind.Error => (Glyph.Error, p.Failure),
            MarkerKind.Idle => (Glyph.Moon, p.TertiaryText),
            MarkerKind.ForkOrigin => ("fork", p.TertiaryText),
            MarkerKind.System => (Glyph.Settings, p.TertiaryText),
            _ => (Glyph.Info, p.TertiaryText),
        };
        var text = Text ?? (Kind == MarkerKind.Idle ? Strings.Get("SessionIdle") : "");
        if (!string.IsNullOrEmpty(Detail) && Kind != MarkerKind.Error) text += " · " + Detail;
        var textBlock = UI.Text(text, D1VTypography.Caption, Kind == MarkerKind.Error ? p.Failure : p.TertiaryText, wrap: true, selectable: Kind == MarkerKind.Error);
        // An error's raw detail (the daemon's message) waits behind "Details"; the line says what happened in words.
        Button? details = null;
        if (Kind == MarkerKind.Error && !string.IsNullOrEmpty(Detail))
        {
            details = UI.Ghost(UI.Text(Strings.Get(_expanded ? "HideDetails" : "ShowDetails"), D1VTypography.Caption, p.SecondaryText), p,
                (_, _) => { _expanded = !_expanded; Rebuild(); }, minHeight: 26);
            details.Padding = new Thickness(8, 2, 8, 2);
            details.VerticalAlignment = VerticalAlignment.Center;
            AutomationProperties.SetItemStatus(details, Strings.Get(_expanded ? "Expanded" : "Collapsed"));
        }
        Button? action = null;
        if (!string.IsNullOrEmpty(ActionText))
        {
            action = UI.Ghost(UI.Text(ActionText!, D1VTypography.Caption, p.Link, D1VTypography.Medium), p,
                (_, _) => ActionInvoked?.Invoke(this, EventArgs.Empty), minHeight: 26);
            action.Padding = new Thickness(8, 2, 8, 2);
            action.VerticalAlignment = VerticalAlignment.Center;
            AutomationProperties.SetName(action, ActionText);
        }
        // One grid, built once with the columns it needs: every element has exactly one parent.
        // (Building a two-column grid first and then a three-column one with the same text block put
        // that block under two parents; XAML threw 0x800F1000 on a later layout pass and the app died.)
        var row = UI.Columns(D1V.Controls.Text.TranscriptMarkerLayout.Columns(details is not null, action is not null), 6,
            StatusGlyphs.ActionIcon(glyph, brush, 12), textBlock, (UIElement?)details ?? action, details is not null ? action : null);
        if (details is not null && _expanded)
        {
            var detail = ToolCallDetail.OutputBox(Detail!, p, null, Strings.Get("Error"));
            return UI.Column(6, row, detail);
        }
        if (Kind == MarkerKind.ForkOrigin && Activated is not null)
        {
            var button = UI.Ghost(row, p, (_, _) => Activated?.Invoke(this, EventArgs.Empty), minHeight: 28);
            button.HorizontalAlignment = HorizontalAlignment.Left;
            button.Margin = new Thickness(-6, 0, 0, 0);
            return button;
        }
        if (Kind == MarkerKind.Error) AutomationProperties.SetLiveSetting(row, AutomationLiveSetting.Assertive);
        return row;
    }
}

/// <summary>
/// The last line while the agent works and nothing else shows it: the live dots, what it is doing
/// and how long the turn has run. Narrator announces changes of the label politely.
/// </summary>
public sealed class LiveStatusLine : D1VControl
{
    public static readonly DependencyProperty LabelProperty = Register<LiveStatusLine, string>(nameof(Label), "");
    public static readonly DependencyProperty SinceProperty = Register<LiveStatusLine, DateTimeOffset?>(nameof(Since));

    public string Label { get => (string)GetValue(LabelProperty); set => SetValue(LabelProperty, value); }
    public DateTimeOffset? Since { get => (DateTimeOffset?)GetValue(SinceProperty); set => SetValue(SinceProperty, value); }

    protected override UIElement Build()
    {
        var p = Palette;
        var label = UI.Text(Label ?? Strings.Get("Thinking"), D1VTypography.Step, p.SecondaryText);
        var row = UI.Row(6, new LiveActivityIndicator(), label, Since is { } since ? new ElapsedLabel { Since = since } : null);
        AutomationProperties.SetName(row, Label ?? Strings.Get("Thinking"));
        AutomationProperties.SetLiveSetting(row, AutomationLiveSetting.Polite);
        return row;
    }
}
