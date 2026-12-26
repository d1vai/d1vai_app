using D1V.Controls;
using D1V.Controls.Markdown;
using D1V.Controls.Text;
using D1V.Controls.Theme;
using D1V.Core.Localization;
using D1V.Core.Transcript;
using D1V.Core.Workbench;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.System;
using CStrings = D1V.Controls.Strings;

namespace D1V.Workbench.Conversation;

/// <summary>
/// The element of one row. Created once per kind and recycled by the list: <see cref="Bind"/>
/// attaches it to a slot and every later change of the slot's row updates the element in place.
/// Focusable as a whole (Up/Down move between rows, the context key opens the row's menu); Tab
/// goes into the row's own buttons and text.
/// </summary>
internal abstract class RowElement : UserControl
{
    private readonly Grid _root = new();
    private Border? _tag;
    private FrameworkElement? _body;

    protected RowElement(ConversationTranscriptView owner)
    {
        Owner = owner;
        IsTabStop = true;
        UseSystemFocusVisuals = true;
        HorizontalContentAlignment = HorizontalAlignment.Stretch;
        _root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        _root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        // The whole width of the row takes the pointer, the gaps between its parts included.
        _root.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        Content = _root;
        // The keyboard on any row of an answer shows that answer's actions, as the pointer does.
        GotFocus += (_, e) =>
        {
            if (e.OriginalSource is Control { FocusState: FocusState.Keyboard } && Row?.AnswerEndSeq is { } end) Owner.Hover.Set(end, true);
        };
        LostFocus += (_, _) => { if (Row?.AnswerEndSeq is { } end) Owner.Hover.Set(end, false); };
        PointerEntered += (_, _) => { if (Row?.AnswerEndSeq is { } end) Owner.Hover.Set(end, true); };
        PointerExited += (_, _) => { if (Row?.AnswerEndSeq is { } end) Owner.Hover.Set(end, false); };
        KeyDown += OnKeyDown;
        ContextRequested += (_, e) =>
        {
            e.Handled = Owner.ShowContextMenu(this, e);
        };
    }

    protected ConversationTranscriptView Owner { get; }
    protected ConversationViewModel Model => Owner.Model!;
    protected D1VPalette Palette => D1VPalette.For(ActualTheme);
    public RowSlot? Slot { get; private set; }
    public ConversationRow? Row => Slot?.Row;

    protected void SetBody(FrameworkElement body)
    {
        if (_body is not null) _root.Children.Remove(_body);
        _body = body;
        Grid.SetRow(body, 1);
        _root.Children.Add(body);
    }

    public void Bind(RowSlot slot)
    {
        Unbind();
        Slot = slot;
        slot.Changed += OnSlotChanged;
        ApplySafely(slot.Row, null);
    }

    public virtual void Unbind()
    {
        if (Slot is null) return;
        Slot.Changed -= OnSlotChanged;
        Slot = null;
    }

    private void OnSlotChanged(RowSlot slot, ConversationRow old) => ApplySafely(slot.Row, old);

    private TextBlock? _fallback;

    /// <summary>
    /// Applies a row at the boundary where the list materializes it: the list calls in from native
    /// code (ItemsRepeater realization, the store's flush), where an exception is not routed to the
    /// app's handler and ends the process. A row that cannot be shown is reported (logged, the
    /// window's "something went wrong" bar) and shows a plain line; the next change of the row tries again.
    /// </summary>
    private void ApplySafely(ConversationRow row, ConversationRow? old)
    {
        try
        {
            ApplyCommon(row);
            Apply(row, old);
            if (_fallback is not null)
            {
                _root.Children.Remove(_fallback);
                _fallback = null;
                if (_body is not null) _body.Visibility = Visibility.Visible;
            }
        }
        catch (Exception error) when (error is not OutOfMemoryException)
        {
            Owner.NoteRowFailure(row, error);
            try
            {
                if (_body is not null) _body.Visibility = Visibility.Collapsed;
                if (_fallback is null)
                {
                    _fallback = new TextBlock { Text = CStrings.Get("RenderFailed"), TextWrapping = TextWrapping.Wrap, FontSize = D1VTypography.Caption, Foreground = Palette.TertiaryText };
                    Grid.SetRow(_fallback, 1);
                    _root.Children.Add(_fallback);
                }
            }
            catch (Exception) { }
        }
    }

    private void ApplyCommon(ConversationRow row)
    {
        var (top, bottom) = TranscriptLayout.RowOverlap(row.IsTight, row is StepGroupRow,
            row is TurnEndRow { Actions: not null, WrapUp: null, OutcomeMarker: null, ShowsSubagentDone: false }, row is UserMessageRow);
        Margin = new Thickness(row.IsIndented ? 22 : 0, top, 0, bottom);
        if (row.AgentTag is { } tag)
        {
            if (_tag is null)
            {
                _tag = UI.Chip(tag, Palette.SecondaryText, Palette, filled: false, glyph: Glyph.Robot);
                _tag.HorizontalAlignment = HorizontalAlignment.Left;
                _tag.Margin = new Thickness(0, 0, 0, 4);
                _root.Children.Add(_tag);
            }
            ToolTipService.SetToolTip(_tag, tag);
            _tag.Visibility = Visibility.Visible;
        }
        else if (_tag is not null)
        {
            _tag.Visibility = Visibility.Collapsed;
        }
        AutomationProperties.SetName(this, SpokenName(row));
    }

    /// <summary>Applies <paramref name="row"/>; <paramref name="old"/> is the previous row of this slot, null on (re)binding.</summary>
    protected abstract void Apply(ConversationRow row, ConversationRow? old);

    /// <summary>What Narrator reads for the row as a whole.</summary>
    protected virtual string SpokenName(ConversationRow row) => "";

    /// <summary>The text Copy in the context menu copies.</summary>
    public virtual string? CopyText => null;

    /// <summary>Hover over the answer this row belongs to changed (only the turn's end row cares).</summary>
    public virtual void HoverChanged(long? hoveredEndSeq) { }

    private void OnKeyDown(object sender, KeyRoutedEventArgs e)
    {
        // Only when the row itself has focus: inside it, the arrows belong to its text and buttons.
        if (!ReferenceEquals(e.OriginalSource, this)) return;
        switch (e.Key)
        {
            case VirtualKey.Up: e.Handled = Owner.MoveFocus(this, -1); break;
            case VirtualKey.Down: e.Handled = Owner.MoveFocus(this, 1); break;
            case VirtualKey.Home: e.Handled = Owner.FocusEdge(first: true); break;
            case VirtualKey.End: e.Handled = Owner.FocusEdge(first: false); break;
        }
    }

    protected static string Shorten(string text, int length = 240) => text.Length <= length ? text : text[..length] + "…";
}

internal sealed class UserRowElement : RowElement
{
    private readonly StackPanel _column = new() { Spacing = 2 };
    private readonly UserMessageBubble _bubble = new() { ShowsActions = false };
    private readonly TurnActionBar _bar = new() { CaptionFirst = true, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 0, -6, 0) };
    private InlineMessageEditor? _editor;

    public UserRowElement(ConversationTranscriptView owner) : base(owner)
    {
        _column.Children.Add(_bubble);
        _column.Children.Add(_bar);
        _bar.TrackHover(this);
        _bar.ActionInvoked += OnAction;
        // "just now" is read again when the line is about to show.
        PointerEntered += (_, _) => RefreshTime();
        GotFocus += (_, _) => RefreshTime();
        SetBody(_column);
    }

    private void RefreshTime()
    {
        if (Message is { } message) _bar.Caption = DurationFormat.Relative(message.SentAt, DateTimeOffset.Now, CStrings.Get);
    }

    public override void Unbind()
    {
        _bar.Reset();
        base.Unbind();
    }

    private UserMessageRow? Message => Row as UserMessageRow;

    public override string? CopyText => Message?.ShownText;

    protected override string SpokenName(ConversationRow row) => CStrings.Get("You") + ": " + Shorten(((UserMessageRow)row).ShownText);

    protected override void Apply(ConversationRow row, ConversationRow? old)
    {
        var message = (UserMessageRow)row;
        var o = old as UserMessageRow;
        if (o is null || o.ShownText != message.ShownText || o.Text != message.Text)
        {
            _bubble.Text = message.Text;
            _bubble.TypedCommand = message.TypedCommandExpansion is null ? null : message.ShownText;
        }
        if (o is null || o.IsRemote != message.IsRemote) _bubble.Caption = message.IsRemote ? ConversationStrings.Get("FromRemote") : null;
        if (o is null || !o.Attachments.Equals(message.Attachments))
            _bubble.Attachments = message.Attachments.Count == 0 ? null : CoreAdapters.Attachments(message.Attachments);
        if (o is null || o.Actions != message.Actions) _bar.Actions = Actions(message.Actions);
        _bar.Caption = DurationFormat.Relative(message.SentAt, DateTimeOffset.Now, CStrings.Get);
        SetEditing(Owner.EditingKey == message.Key);
    }

    private static List<TurnAction> Actions(UserMessageActions a)
    {
        var actions = new List<TurnAction>(4);
        if (a.ShowsFork) actions.Add(new TurnAction("fork", "fork", TurnActions.ForkTitle, a.ForkDetail, a.ForkEnabled));
        if (a.ShowsRewind) actions.Add(new TurnAction("rewind", Glyph.Undo, UserMessageActionsModel.RewindTitle, a.RewindDetail, a.RewindEnabled));
        if (a.ShowsEdit) actions.Add(new TurnAction("edit", Glyph.Edit, UserMessageActionsModel.EditTitle, a.EditDetail, a.EditEnabled));
        actions.Add(new TurnAction("copy", Glyph.Copy, TurnActions.CopyTitle(false)));
        return actions;
    }

    private void OnAction(object? sender, ActionInvokedEventArgs e)
    {
        if (Message is not { } message) return;
        switch (e.Id)
        {
            case "fork":
                if (message.Actions.ForkEndSeq is { } end) Owner.Fork(end, fromAnswer: false);
                break;
            case "rewind":
                Owner.ConfirmRewind(message);
                break;
            case "edit":
                Owner.BeginEdit(message.Key);
                break;
            case "copy":
                UI.CopyText(message.ShownText);
                _bar.Flash("copy");
                break;
        }
    }

    public void SetEditing(bool editing)
    {
        if (editing == (_editor is not null)) return;
        if (!editing)
        {
            _column.Children.Remove(_editor);
            _editor = null;
            _bubble.Visibility = Visibility.Visible;
            _bar.Visibility = Visibility.Visible;
            return;
        }
        if (Message is not { } message) return;
        _editor = new InlineMessageEditor { Text = message.Text, Attachments = _bubble.Attachments, Margin = new Thickness(60, 0, 0, 0) };
        AutomationProperties.SetName(_editor, MessageEdit.AccessibilityLabel);
        ToolTipService.SetToolTip(_editor, MessageEdit.SaveHint);
        _editor.Saved += (_, args) => D1V.Controls.AsyncHandler.Run(async () =>
        {
            if (Message is not { } current || _editor is not { } editor) return;
            if (!Model.CanSaveEdit(current, args.Text))
            {
                editor.Error = current.Actions.EditEnabled ? null : current.Actions.EditDetail;
                return;
            }
            string? error;
            try
            {
                if (await Owner.ChooseEditScopeAsync(current) is not { } scope) return;
                error = await Model.SaveEditAsync(current, args.Text, scope);
            }
            catch (Exception e) { error = Core.Store.LocalAgentStore.Message(e); }
            if (error is null) Owner.EndEdit(current.Key);
            else if (_editor is not null) _editor.Error = error;
        });
        _editor.Canceled += (_, _) => Owner.EndEdit(message.Key);
        _bubble.Visibility = Visibility.Collapsed;
        _bar.Visibility = Visibility.Collapsed;
        _column.Children.Insert(0, _editor);
        _editor.Loaded += (_, _) => _editor?.FocusEditor();
    }
}

internal sealed class AssistantRowElement : RowElement
{
    private readonly MarkdownView _markdown = new();
    private readonly StackPanel _partial;

    public AssistantRowElement(ConversationTranscriptView owner) : base(owner)
    {
        var p = Palette;
        // Under an answer the turn did not finish: says the text stops where the turn stopped.
        _partial = UI.Row(6, UI.Icon(Glyph.Warning, 12, p.Waiting), UI.Text(CStrings.Get("PartialAnswer"), D1VTypography.Caption, p.SecondaryText, wrap: true));
        _partial.Visibility = Visibility.Collapsed;
        SetBody(UI.Column(6, _markdown, _partial));
    }

    // The whole answer, also from one part of a long one.
    public override string? CopyText => (Row as AssistantRow)?.FullText;

    protected override string SpokenName(ConversationRow row) =>
        CStrings.Get("Agent") + ": " + Shorten(((AssistantRow)row).Markdown) + (((AssistantRow)row).ShowsPartialNote ? " (" + CStrings.Get("PartialAnswer") + ")" : "");

    protected override void Apply(ConversationRow row, ConversationRow? old)
    {
        var answer = (AssistantRow)row;
        if (_markdown.Text != answer.Markdown) _markdown.Text = answer.Markdown;
        _partial.Visibility = answer.ShowsPartialNote ? Visibility.Visible : Visibility.Collapsed;
    }
}

internal sealed class ToolRowElement : RowElement
{
    private readonly ToolCallRow _tool = new();

    public ToolRowElement(ConversationTranscriptView owner) : base(owner) => SetBody(_tool);

    public override string? CopyText => (Row as ToolRow)?.Call.Result?.Output;

    protected override string SpokenName(ConversationRow row) => ((ToolRow)row).Call.Name ?? "";

    protected override void Apply(ConversationRow row, ConversationRow? old)
    {
        var tool = (ToolRow)row;
        if (old is null) _tool.IsExpanded = Owner.IsExpanded(row.Key);
        _tool.Call = CoreAdapters.Tool(tool.Call, tool.Item.At, Owner.SessionTitle);
    }

    public override void Unbind()
    {
        if (Row is { } row) Owner.SetExpanded(row.Key, _tool.IsExpanded);
        base.Unbind();
    }
}

internal sealed class StepGroupRowElement : RowElement
{
    private readonly StepGroupView _group = new();

    public StepGroupRowElement(ConversationTranscriptView owner) : base(owner)
    {
        SetBody(_group);
        _group.TaskRequested += Owner.ShowTask;
    }

    protected override string SpokenName(ConversationRow row) => ((StepGroupRow)row).Group.FullSummary;

    protected override void Apply(ConversationRow row, ConversationRow? old)
    {
        if (old is null)
        {
            _group.ResetLive();
            _group.IsExpanded = Owner.IsExpanded(row.Key);
        }
        _group.Group = CoreAdapters.Group((StepGroupRow)row, Owner.SessionTitle);
    }

    public override void Unbind()
    {
        if (Row is { } row) Owner.SetExpanded(row.Key, _group.IsExpanded);
        base.Unbind();
    }
}

internal sealed class PlanRowElement : RowElement
{
    private readonly PlanCard _plan = new();

    public PlanRowElement(ConversationTranscriptView owner) : base(owner) => SetBody(_plan);

    protected override void Apply(ConversationRow row, ConversationRow? old)
    {
        var plan = (PlanRow)row;
        _plan.IsLive = plan.IsLive;
        _plan.Steps = CoreAdapters.Plan(plan.List);
    }
}

internal sealed class ApprovalRowElement : RowElement
{
    private readonly ApprovalCard _card = new();

    public ApprovalRowElement(ConversationTranscriptView owner) : base(owner)
    {
        SetBody(_card);
        _card.Decided += (_, e) =>
        {
            if (Row is not ApprovalRow row) return;
            Model.Respond(row.Entry, CoreAdapters.Decision(e.Decision), e.Note);
            // The buttons go away with the answer: without this, focus lands on whatever comes next.
            Owner.FocusComposer();
        };
    }

    protected override string SpokenName(ConversationRow row) => ((ApprovalRow)row).Entry.Approval.Summary;

    protected override void Apply(ConversationRow row, ConversationRow? old)
    {
        ViewportChanged(Owner.Scroller.ViewportHeight);
        if (old is null) _card.IsExpanded = Owner.IsExpanded(row.Key);
        _card.Approval = CoreAdapters.Approval(((ApprovalRow)row).Entry);
    }

    public override void Unbind()
    {
        if (Row is { } row) Owner.SetExpanded(row.Key, _card.IsExpanded);
        base.Unbind();
    }

    public bool FocusAllow() => _card.FocusAllow(FocusState.Keyboard);

    public void ViewportChanged(double height) => _card.MaxDiffHeight = ApprovalCardRules.DiffHeight(height);
}

/// <summary>The end of a turn: wrap-up, a marker when it did not complete, and the answer's action bar.</summary>
internal sealed class TurnEndRowElement : RowElement
{
    private readonly StackPanel _column = new() { Spacing = 6 };
    private readonly WrapUpBox _wrapUp = new();
    private readonly TranscriptMarker _marker = new() { Kind = MarkerKind.Info };
    private readonly TurnActionBar _bar = new() { Margin = new Thickness(-6, 0, 0, 0) };
    private bool _hovered;

    public TurnEndRowElement(ConversationTranscriptView owner) : base(owner)
    {
        _column.Children.Add(_wrapUp);
        _column.Children.Add(_marker);
        _column.Children.Add(_bar);
        _bar.TrackHover(this);
        _bar.ActionInvoked += OnAction;
        _wrapUp.ActionInvoked += (_, e) => Model.SendQuickReply(e.Text);
        _marker.ActionInvoked += (_, _) =>
        {
            if (End is { } end && Model.Retry(end)) Owner.FocusComposer();
        };
        SetBody(_column);
    }

    private TurnEndRow? End => Row as TurnEndRow;

    public override string? CopyText => End is { } end ? Model.AnswerText(end.Item.Seq) : null;

    public override void Unbind()
    {
        _bar.Reset();
        _hovered = false;
        base.Unbind();
    }

    protected override string SpokenName(ConversationRow row)
    {
        var end = (TurnEndRow)row;
        return string.Join(", ", new[] { end.WrapUp?.Recap is { } recap ? Shorten(recap) : null, end.OutcomeMarker, end.Detail }.Where(s => !string.IsNullOrEmpty(s)));
    }

    protected override void Apply(ConversationRow row, ConversationRow? old)
    {
        var end = (TurnEndRow)row;
        if (end.WrapUp is { } wrapUp)
        {
            _wrapUp.ShowsActions = end.IsLatest;
            _wrapUp.WrapUp = CoreAdapters.WrapUp(wrapUp);
            _wrapUp.Visibility = Visibility.Visible;
        }
        else _wrapUp.Visibility = Visibility.Collapsed;

        if (end.OutcomeMarker is { } outcome)
        {
            // A turn that did not finish says so all the time, not only under the pointer.
            _marker.Text = outcome;
            _marker.Detail = end.Actions is null ? end.Detail : null;
            _marker.ActionText = end.CanRetry ? L.T("Retry") : null;
            _marker.Visibility = Visibility.Visible;
        }
        else if (end.ShowsSubagentDone)
        {
            _marker.Text = LocalAgentStyle.OutcomeTitle(end.Outcome);
            _marker.Detail = end.Detail;
            _marker.ActionText = null;
            _marker.Visibility = Visibility.Visible;
        }
        else _marker.Visibility = Visibility.Collapsed;

        if (end.Actions is { } a)
        {
            var actions = new List<TurnAction> { new("copy", Glyph.Copy, TurnActions.CopyTitle(false)) };
            if (a.ShowsFork) actions.Add(new TurnAction("fork", "fork", TurnActions.ForkTitle, TurnActions.ForkDetail, a.ForkEnabled));
            if (a.ShowsReadAloud)
                actions.Add(a.IsSpeaking
                    ? new TurnAction("readAloud", Glyph.StopSpeaking, L.T("Stop reading"))
                    : new TurnAction("readAloud", Glyph.Speaker, L.T("Read aloud")));
            if (a.ShowsSideChat) actions.Add(new TurnAction("sideChat", Glyph.Chat, TurnActions.SideChatTitle, TurnActions.SideChatDetail));
            if (old is not TurnEndRow { Actions: { } previous } || previous != a) _bar.Actions = actions;
            _bar.Caption = a.Detail;
            _bar.Visibility = Visibility.Visible;
            ApplyPin(a);
        }
        else _bar.Visibility = Visibility.Collapsed;
    }

    public override void HoverChanged(long? hoveredEndSeq)
    {
        _hovered = End is { } end && hoveredEndSeq == end.Item.Seq;
        if (End?.Actions is { } a) ApplyPin(a);
    }

    private void ApplyPin(AnswerActions a) => _bar.IsPinned = _hovered || a.IsSpeaking || !a.ForkEnabled && a.ShowsFork && Model.Busy;

    private void OnAction(object? sender, ActionInvokedEventArgs e)
    {
        if (End is not { } end) return;
        switch (e.Id)
        {
            case "copy":
                UI.CopyText(Model.AnswerText(end.Item.Seq));
                _bar.Flash("copy");
                break;
            case "fork":
                Owner.Fork(end.Item.Seq, fromAnswer: true);
                break;
            case "readAloud":
                Model.ToggleReadAloud(end.Item.Seq);
                break;
            case "sideChat":
                Model.AskInSideChat();
                Owner.OpenSideChat();
                break;
        }
    }
}

internal sealed class MarkerRowElement : RowElement
{
    private readonly TranscriptMarker _marker = new();

    public MarkerRowElement(ConversationTranscriptView owner) : base(owner)
    {
        SetBody(_marker);
        _marker.Activated += (_, _) =>
        {
            if (Row is MarkerRow { Target: { } target }) Owner.ShowSession(target);
        };
    }

    public override string? CopyText => Row is MarkerRow m ? m.Detail is { } d ? m.Text + "\n" + d : m.Text : null;

    protected override string SpokenName(ConversationRow row) => ((MarkerRow)row).Text;

    protected override void Apply(ConversationRow row, ConversationRow? old)
    {
        var marker = (MarkerRow)row;
        _marker.Kind = marker.MarkerKind switch
        {
            ConversationMarkerKind.Compaction => MarkerKind.Compaction,
            ConversationMarkerKind.ForkOrigin => MarkerKind.ForkOrigin,
            ConversationMarkerKind.Idle => MarkerKind.Idle,
            ConversationMarkerKind.System => MarkerKind.System,
            ConversationMarkerKind.Error => MarkerKind.Error,
            _ => MarkerKind.Info,
        };
        _marker.Text = marker.Text;
        _marker.Detail = marker.Detail;
    }
}

/// <summary>
/// A background task's result: one compact row with the task's name and a way to it, which opens to
/// the result's Markdown (collapsed by default, as on the Mac).
/// </summary>
internal sealed class BackgroundResultRowElement : RowElement
{
    private readonly TextBlock _title;
    private readonly FontIcon _chevron;
    private readonly Button _toggle;
    private readonly StackPanel _column = new();
    private readonly Button _show;
    private MarkdownView? _body;
    private bool _open;

    public BackgroundResultRowElement(ConversationTranscriptView owner) : base(owner)
    {
        var p = Palette;
        _title = UI.Text("", D1VTypography.Caption, p.SecondaryText, D1VTypography.Medium);
        _chevron = UI.Chevron(p, false);
        _toggle = Disclosure.Mark(UI.Ghost(UI.Columns("auto,*,auto", 8, UI.Icon(Glyph.Tasks, 12, p.SecondaryText), _title, _chevron), p, (_, _) =>
        {
            if (Row is not BackgroundResultRow row) return;
            _open = !_open;
            Owner.SetExpanded(row.Key, _open);
            Show(row);
        }, minHeight: 32));
        _toggle.HorizontalAlignment = HorizontalAlignment.Stretch;
        _toggle.HorizontalContentAlignment = HorizontalAlignment.Stretch;
        _toggle.Padding = new Thickness(12, 6, 12, 6);
        _show = UI.Ghost(UI.Text(ConversationStrings.Get("ShowTask"), D1VTypography.Caption, p.Link), p, (_, _) =>
        {
            if (Row is BackgroundResultRow { Result.TaskId: { } task }) Owner.ShowTask(task);
        });
        _show.Margin = new Thickness(0, 0, 4, 0);
        _column.Children.Add(UI.Columns("*,auto", 4, _toggle, _show));
        SetBody(new Border
        {
            Child = _column,
            Background = p.Surface,
            BorderBrush = p.Divider,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(8),
        });
    }

    public override string? CopyText => (Row as BackgroundResultRow)?.Result.Body;

    protected override string SpokenName(ConversationRow row) => ConversationStrings.Get("BackgroundResult") + ": " + Shorten(((BackgroundResultRow)row).Result.Body);

    protected override void Apply(ConversationRow row, ConversationRow? old)
    {
        if (old is null) _open = Owner.IsExpanded(row.Key);
        Show((BackgroundResultRow)row);
    }

    private void Show(BackgroundResultRow row)
    {
        var result = row.Result;
        var title = ConversationStrings.Get("BackgroundResult");
        if (result.Name is { Length: > 0 } name) title += " · " + name;
        if (result.Status is { Length: > 0 } status) title += " · " + status;
        _title.Text = title;
        ToolTipService.SetToolTip(_toggle, title);
        AutomationProperties.SetName(_toggle, title);
        AutomationProperties.SetItemStatus(_toggle, CStrings.Get(_open ? "Expanded" : "Collapsed"));
        _chevron.Glyph = _open ? Glyph.ChevronDown : Glyph.ChevronRight;
        _show.Visibility = result.TaskId is null ? Visibility.Collapsed : Visibility.Visible;
        if (_open)
        {
            if (_body is null)
            {
                _body = new MarkdownView { Margin = new Thickness(12, 0, 12, 12) };
                _column.Children.Add(_body);
            }
            if (_body.Text != result.Body) _body.Text = result.Body;
        }
        else if (_body is not null)
        {
            _column.Children.Remove(_body);
            _body = null;
        }
    }
}

/// <summary>
/// Streaming text: appends only what arrived since the last frame to the incremental Markdown view
/// (the row carries the stream and a length, never a copy of the whole answer per frame). When the
/// stream ends the element is recycled: it lets go of the answer's text and elements then, so a
/// pooled element does not keep the last streamed answer alive.
/// </summary>
internal sealed class LiveTextRowElement : RowElement
{
    private readonly StreamingMarkdownView _markdown = new();
    private LocalLiveStream? _stream;
    private int _shownLength;
    /// <summary>Leaves a plan's tag lines out of the text as it arrives.</summary>
    private LocalPlanTagFilter _filter = new();

    public LiveTextRowElement(ConversationTranscriptView owner) : base(owner) => SetBody(_markdown);

    public override string? CopyText => (Row as LiveTextRow) is { } live ? LocalProposedPlan.Plain(live.Text) : null;

    protected override void Apply(ConversationRow row, ConversationRow? old)
    {
        var live = (LiveTextRow)row;
        if (ReferenceEquals(live.Stream, _stream) && live.Length >= _shownLength)
        {
            // The same stream grew: append the new part only.
            if (live.Length > _shownLength && _filter.Feed(live.Appended(_shownLength)) is { Length: > 0 } more) _markdown.Append(more);
        }
        else
        {
            // Another stream (recycled element, or a snapshot replaced the text after a reconnect).
            _filter = new LocalPlanTagFilter();
            _markdown.Text = _filter.Feed(live.Text);
        }
        _stream = live.Stream;
        _shownLength = live.Length;
    }

    public override void Unbind()
    {
        var slot = Slot;
        base.Unbind();
        if (slot is null) return;
        _stream = null;
        _shownLength = 0;
        _markdown.Text = "";
        // The stream ended (its row left the list), not just scrolled out of view.
        if (!Model.Rows.Contains(slot)) Owner.NoteStreamEnded();
    }
}

/// <summary>The turn died with the local service: a notice that says so, with Retry when there is a message to send again.</summary>
internal sealed class InterruptedRowElement : RowElement
{
    private readonly TranscriptMarker _marker = new() { Kind = MarkerKind.Error };

    public InterruptedRowElement(ConversationTranscriptView owner) : base(owner)
    {
        SetBody(_marker);
        _marker.ActionInvoked += (_, _) =>
        {
            if (Row is InterruptedRow row && Model.Retry(row)) Owner.FocusComposer();
        };
    }

    public static string Notice => L.T("The local service restarted; this turn was interrupted.");

    public override string? CopyText => Notice;

    protected override string SpokenName(ConversationRow row) => Notice;

    protected override void Apply(ConversationRow row, ConversationRow? old)
    {
        var interrupted = (InterruptedRow)row;
        _marker.Text = Notice;
        _marker.ActionText = interrupted.CanRetry ? L.T("Retry") : null;
    }
}

/// <summary>A streaming thought on the live line; it opens to a box of its last lines.</summary>
internal sealed class LiveReasoningRowElement : RowElement
{
    private readonly LiveLine _line = new();
    private readonly Button _button;
    private readonly StackPanel _column = new() { Spacing = 4 };
    private LiveThoughtBox? _box;
    private bool _open;

    public LiveReasoningRowElement(ConversationTranscriptView owner) : base(owner)
    {
        var p = Palette;
        _button = new Button
        {
            Content = _line, Height = 30, Padding = new Thickness(4, 3, 6, 3), Margin = new Thickness(-4, 0, 0, 0),
            MinHeight = 30, BorderThickness = new Thickness(0), CornerRadius = new CornerRadius(6),
            HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
        };
        UI.StyleButton(_button, p.Transparent, p.Hover, p.Pressed, p.SecondaryText);
        Disclosure.Mark(_button);
        _button.Click += (_, _) =>
        {
            _open = !_open;
            if (Row is { } row)
            {
                Owner.SetExpanded(row.Key, _open);
                Show((LiveReasoningRow)row);
            }
        };
        _column.Children.Add(_button);
        SetBody(_column);
        AutomationProperties.SetLiveSetting(this, AutomationLiveSetting.Off);
    }

    protected override string SpokenName(ConversationRow row) => ConversationStrings.Get("Thinking");

    protected override void Apply(ConversationRow row, ConversationRow? old)
    {
        if (old is null)
        {
            _line.Reset();
            _open = Owner.IsExpanded(row.Key);
        }
        Show((LiveReasoningRow)row);
    }

    private void Show(LiveReasoningRow live)
    {
        DateTimeOffset? since = live.Since is { } at ? DateTimeOffset.FromUnixTimeMilliseconds(at) : null;
        _line.Show(ConversationStrings.Get("Thinking"), null, since, _open,
            _open ? null : () => Row is LiveReasoningRow now ? LiveReasoning.Headline(now.Preview) : null);
        AutomationProperties.SetName(_button, ConversationStrings.Get("Thinking"));
        if (_open && _box is null)
        {
            _box = new LiveThoughtBox { Thought = () => (Row as LiveReasoningRow)?.Preview };
            _column.Children.Add(_box);
        }
        else if (!_open && _box is not null)
        {
            _column.Children.Remove(_box);
            _box = null;
        }
    }
}

internal sealed class LiveStatusRowElement : RowElement
{
    private readonly LiveLine _line = new();

    public LiveStatusRowElement(ConversationTranscriptView owner) : base(owner)
    {
        // Where the lines that replace this one have their button.
        _line.Margin = new Thickness(0, 3, 0, 3);
        SetBody(_line);
    }

    protected override string SpokenName(ConversationRow row) => ConversationStrings.Get("Thinking");

    protected override void Apply(ConversationRow row, ConversationRow? old)
    {
        if (old is null) _line.Reset();
        _line.Show(ConversationStrings.Get("Thinking"), null,
            ((LiveStatusRow)row).Since is { } since ? DateTimeOffset.FromUnixTimeMilliseconds(since) : null, null, null);
    }
}

/// <summary>Consecutive file edits in one card.</summary>
internal sealed class EditGroupRowElement : RowElement
{
    private readonly EditGroupView _card = new();

    public EditGroupRowElement(ConversationTranscriptView owner) : base(owner) => SetBody(_card);

    public override string? CopyText => Row is EditGroupRow row
        ? string.Join("\n", row.Calls.Select(c => c.Diff).Where(d => !string.IsNullOrEmpty(d)))
        : null;

    protected override string SpokenName(ConversationRow row) => CoreAdapters.Edits((EditGroupRow)row).Edits[^1].Title;

    protected override void Apply(ConversationRow row, ConversationRow? old)
    {
        if (old is null) _card.IsExpanded = Owner.IsExpanded(row.Key);
        _card.Group = CoreAdapters.Edits((EditGroupRow)row);
    }

    public override void Unbind()
    {
        if (Row is { } row) Owner.SetExpanded(row.Key, _card.IsExpanded);
        base.Unbind();
    }
}

/// <summary>Connects a browser through the D1V extension; the status is read while the card is on screen.</summary>
internal sealed class BrowserConnectRowElement : RowElement
{
    private readonly BrowserConnectView _view = new();

    public BrowserConnectRowElement(ConversationTranscriptView owner) : base(owner) => SetBody(_view);

    protected override string SpokenName(ConversationRow row) => L.T("Connect your browser");

    protected override void Apply(ConversationRow row, ConversationRow? old) => _view.Connection = Model.Store.Browser;

    public override void Unbind()
    {
        _view.Connection = null;
        base.Unbind();
    }
}

/// <summary>Above the oldest row held: a spinner while the page before loads, Retry when that failed.</summary>
internal sealed class EarlierRowElement : RowElement
{
    private readonly ProgressRing _ring = new() { Width = 16, Height = 16, IsActive = true };
    private readonly Button _retry;
    private readonly Grid _box = new() { Height = 28 };

    public EarlierRowElement(ConversationTranscriptView owner) : base(owner)
    {
        var p = Palette;
        _retry = UI.Ghost(UI.Text(L.T("Retry"), D1VTypography.Caption, p.Link), p, (_, _) => D1V.Controls.AsyncHandler.Run(Model.LoadEarlierAsync), minHeight: 26);
        _retry.HorizontalAlignment = HorizontalAlignment.Center;
        _ring.HorizontalAlignment = HorizontalAlignment.Center;
        _box.Children.Add(_ring);
        _box.Children.Add(_retry);
        SetBody(_box);
    }

    protected override string SpokenName(ConversationRow row) => ((EarlierRow)row).Error ?? L.T("Loading earlier messages");

    protected override void Apply(ConversationRow row, ConversationRow? old)
    {
        var error = ((EarlierRow)row).Error;
        _ring.Visibility = error is null ? Visibility.Visible : Visibility.Collapsed;
        _ring.IsActive = error is null;
        _retry.Visibility = error is null ? Visibility.Collapsed : Visibility.Visible;
        ToolTipService.SetToolTip(_retry, error);
    }
}

internal sealed class PendingRowElement : RowElement
{
    private readonly PendingMessageBubble _bubble = new();

    public PendingRowElement(ConversationTranscriptView owner) : base(owner)
    {
        SetBody(_bubble);
        _bubble.SendNowRequested += (_, _) => D1V.Controls.AsyncHandler.Run(async () =>
        {
            try { if (Row is PendingRow row) await Model.SendNowAsync(row); }
            catch (Exception error) { Owner.ReportFailure(error); }
        });
        _bubble.CancelAndEditRequested += (_, _) => D1V.Controls.AsyncHandler.Run(async () =>
        {
            try
            {
                if (Row is PendingRow row)
                {
                    await Model.CancelAndEditAsync(row);
                    Owner.FocusComposer();
                }
            }
            catch (Exception error) { Owner.ReportFailure(error); }
        });
    }

    public override string? CopyText => (Row as PendingRow)?.CopyText;

    protected override string SpokenName(ConversationRow row) => PendingMessageRowModel.AccessibilityLabel + ": " + Shorten(((PendingRow)row).ShownText);

    protected override void Apply(ConversationRow row, ConversationRow? old)
    {
        var pending = (PendingRow)row;
        _bubble.Text = pending.ShownText;
        _bubble.Delivery = pending.Entry.Delivery == Core.Protocol.LocalDelivery.Steer ? PendingDelivery.Steer : PendingDelivery.Queue;
        _bubble.CanSendNow = pending.ShowsSendNow && pending.SendNowEnabled;
        _bubble.Attachments = pending.Entry.Attachments.Count == 0 ? null : CoreAdapters.Attachments(pending.Entry.Attachments);
        ToolTipService.SetToolTip(_bubble, pending.Tooltip);
    }
}
