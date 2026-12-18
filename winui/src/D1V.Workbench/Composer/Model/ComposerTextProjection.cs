using D1V.Core.Composer;

namespace D1V.Workbench.Composer;

/// <summary>
/// How Core's draft (<see cref="ComposerText"/>, one placeholder character per mention chip) reads
/// in a plain text box: each chip is written as its <c>@label</c> token. Maps offsets both ways and
/// turns a text box edit into the model edit Core expects. An edit that touches a token's inside
/// takes the whole chip (a chip is deleted as a unit), and the view then shows the model's text again.
/// </summary>
public sealed class ComposerTextProjection
{
    private readonly int[] _modelToView;

    private ComposerTextProjection(ComposerText model, string view, int[] modelToView)
    {
        Model = model;
        View = view;
        _modelToView = modelToView;
    }

    public ComposerText Model { get; }
    /// <summary>What the text box shows.</summary>
    public string View { get; }

    public static ComposerTextProjection Of(ComposerText model)
    {
        var map = new int[model.Length + 1];
        var view = new System.Text.StringBuilder(model.Length + 16);
        for (var i = 0; i < model.Length; i++)
        {
            map[i] = view.Length;
            var c = model.String[i];
            if (c == ComposerChip.Placeholder && model.ChipAt(i) is { } chip) view.Append(chip.Token);
            else view.Append(c);
        }
        map[model.Length] = view.Length;
        return new ComposerTextProjection(model, view.ToString(), map);
    }

    /// <summary>The view offset of model offset <paramref name="index"/>.</summary>
    public int ViewIndex(int index) => _modelToView[Math.Clamp(index, 0, _modelToView.Length - 1)];

    /// <summary>The model offset at or before view offset <paramref name="viewIndex"/> (inside a token: the chip's start).</summary>
    public int ModelIndexFloor(int viewIndex)
    {
        var lo = 0;
        var hi = _modelToView.Length - 1;
        while (lo < hi)
        {
            var mid = (lo + hi + 1) / 2;
            if (_modelToView[mid] <= viewIndex) lo = mid; else hi = mid - 1;
        }
        return lo;
    }

    /// <summary>The model offset at or after view offset <paramref name="viewIndex"/> (inside a token: after the chip).</summary>
    public int ModelIndexCeiling(int viewIndex)
    {
        var floor = ModelIndexFloor(viewIndex);
        return _modelToView[floor] == viewIndex ? floor : Math.Min(floor + 1, _modelToView.Length - 1);
    }

    public ComposerTextRange ModelRange(int viewStart, int viewLength)
    {
        var start = ModelIndexFloor(viewStart);
        var end = ModelIndexCeiling(viewStart + viewLength);
        return new ComposerTextRange(start, Math.Max(0, end - start));
    }

    /// <summary>The model edit that turns <see cref="View"/> into <paramref name="newView"/> (one changed run: the common prefix and suffix stay).</summary>
    public (ComposerTextRange Range, string Replacement)? EditFor(string newView)
    {
        var old = View;
        if (old == newView) return null;
        var prefix = 0;
        var max = Math.Min(old.Length, newView.Length);
        while (prefix < max && old[prefix] == newView[prefix]) prefix++;
        var suffix = 0;
        while (suffix < max - prefix && old[old.Length - 1 - suffix] == newView[newView.Length - 1 - suffix]) suffix++;
        var removedLength = old.Length - prefix - suffix;
        var inserted = newView.Substring(prefix, newView.Length - prefix - suffix);
        // An edit that reaches into a token takes the whole chip, as Backspace on a chip does on the Mac.
        return (ModelRange(prefix, removedLength), inserted);
    }

    /// <summary>The model selection for a view selection.</summary>
    public ComposerTextRange ModelSelection(int viewStart, int viewLength) =>
        viewLength == 0 ? ComposerTextRange.Caret(ModelIndexFloor(viewStart)) : ModelRange(viewStart, viewLength);
}
