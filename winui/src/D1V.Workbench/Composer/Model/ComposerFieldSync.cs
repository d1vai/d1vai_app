using D1V.Core.Composer;

namespace D1V.Workbench.Composer;

/// <summary>
/// Keeps a plain text box and Core's draft (<see cref="ComposerSessionState"/>) in step without the
/// two fighting. The box owns what the user is typing; the model follows it. The model is written
/// back into the box only when it changed for another reason (a recalled message, an accepted menu
/// row, a cleared draft) or when it reads differently from the box (a chip removed whole).
/// <para>
/// Two rules the view must keep, both learnt from WinUI's TextBox:
/// <list type="bullet">
/// <item>SelectionChanged is raised before TextChanged. A selection reported while the box's text
/// differs from the model's is a caret in text the model has not seen yet: it is ignored (the text
/// edit that follows carries the caret). Reporting it moved the model's caret, which wrote the stale
/// text back into the box: Backspace and Ctrl+A, Backspace undid themselves.</item>
/// <item>While an input method composes, nothing is written into the box (that cancels or freezes
/// the composition, leaving <c>ni'hao</c> instead of 你好) and no selection is reported.
/// The edits still reach the model, marked as composing; when the composition ends the two are
/// reconciled once.</item>
/// </list>
/// </para>
/// </summary>
public sealed class ComposerFieldSync
{
    private readonly ComposerSessionState _state;
    private int _viewEvents;

    public ComposerFieldSync(ComposerSessionState state)
    {
        _state = state;
        Projection = ComposerTextProjection.Of(state.Text);
    }

    /// <summary>The model text as last shown in (or taken from) the box.</summary>
    public ComposerTextProjection Projection { get; private set; }

    /// <summary>An input method has marked text in the box.</summary>
    public bool IsComposing { get; private set; }

    /// <summary>The model is being updated from the box: its change notifications must not write the box.</summary>
    public bool IsHandlingViewEvent => _viewEvents > 0;

    /// <summary>What the box should show, and where its selection goes (view offsets).</summary>
    public readonly record struct FieldContent(string Text, int SelectionStart, int SelectionLength);

    /// <summary>
    /// The box's text changed (typing, Backspace, Delete, paste, IME). Updates the model and returns
    /// what the box must show instead, or null when the box is right as it is.
    /// <paramref name="view"/> uses <c>\n</c> for line breaks.
    /// </summary>
    public FieldContent? ViewTextChanged(string view, int selectionStart, int selectionLength)
    {
        if (Projection.EditFor(view) is not { } edit) return null;
        _viewEvents++;
        try
        {
            _state.ViewReplaced(edit.Range, edit.Replacement, IsComposing);
            Projection = ComposerTextProjection.Of(_state.Text);
            if (Projection.View == view)
            {
                // The model's caret follows the box's (an insertion before the end, a forward delete).
                if (!IsComposing) _state.ViewSelectionChanged(Projection.ModelSelection(Clamp(selectionStart, view), Math.Max(0, selectionLength)));
                return null;
            }
        }
        finally { _viewEvents--; }
        // The model reads differently (a chip or command token removed whole): show it, unless an
        // input method is composing, which must not be disturbed.
        return IsComposing ? null : ModelContent();
    }

    /// <summary>
    /// The box's selection moved. Reported to the model only when the box shows the model's text and
    /// no input method composes; otherwise a text change is on its way and carries the caret.
    /// </summary>
    public void ViewSelectionChanged(string view, int selectionStart, int selectionLength)
    {
        if (IsComposing || view != Projection.View) return;
        _viewEvents++;
        try { _state.ViewSelectionChanged(Projection.ModelSelection(Clamp(selectionStart, view), Math.Max(0, selectionLength))); }
        finally { _viewEvents--; }
    }

    public void CompositionStarted() => IsComposing = true;

    /// <summary>
    /// The input method committed or abandoned its text. Takes the box's final text into the model
    /// and returns what the box must show if the model reads differently, else null.
    /// </summary>
    public FieldContent? CompositionEnded(string view, int selectionStart, int selectionLength)
    {
        IsComposing = false;
        var fix = ViewTextChanged(view, selectionStart, selectionLength);
        _viewEvents++;
        try
        {
            _state.ViewCompositionEnded();
            if (fix is null && view == Projection.View)
                _state.ViewSelectionChanged(Projection.ModelSelection(Clamp(selectionStart, view), Math.Max(0, selectionLength)));
        }
        finally { _viewEvents--; }
        return fix;
    }

    /// <summary>
    /// The model changed (a notification of Text or Selection). Returns what the box must show (text
    /// and selection), or null when it must be left alone: the change came from the box itself, an
    /// input method is composing, or the box already shows it (unless <paramref name="force"/>).
    /// </summary>
    public FieldContent? ModelChanged(string view, int selectionStart, int selectionLength, bool force = false)
    {
        if (IsHandlingViewEvent || IsComposing) return null;
        Projection = ComposerTextProjection.Of(_state.Text);
        var content = ModelContent();
        if (!force && content.Text == view && content.SelectionStart == selectionStart && content.SelectionLength == selectionLength) return null;
        return content;
    }

    private FieldContent ModelContent()
    {
        var shown = Projection.View;
        var selection = _state.Selection;
        var start = Math.Clamp(Projection.ViewIndex(selection.Location), 0, shown.Length);
        var end = Math.Clamp(Projection.ViewIndex(selection.Location + selection.Length), start, shown.Length);
        return new FieldContent(shown, start, end - start);
    }

    private static int Clamp(int index, string view) => Math.Clamp(index, 0, view.Length);
}
