using D1V.Core.Protocol;

namespace D1V.Workbench.Common;

/// <summary>What the model picker's right column shows.</summary>
public enum ModelPickerPane
{
    Models,
    /// <summary>The catalogue has not arrived.</summary>
    Loading,
    /// <summary>The catalogue could not be read: Retry.</summary>
    Failed,
    /// <summary>The daemon listed no models at all.</summary>
    Empty,
    /// <summary>The picked agent cannot answer until the user signs in.</summary>
    SignIn,
    /// <summary>The picked provider cannot be used and has no models to show.</summary>
    Unavailable,
    /// <summary>The search matches nothing.</summary>
    NoMatches,
}

public enum ModelPickerColumn { Providers, Models }

public enum ModelPickerKey { Up, Down, Left, Right, Enter }

public enum ModelPickerKeyResult
{
    /// <summary>The search field handles it (moving its caret).</summary>
    PassThrough,
    Handled,
    /// <summary>Choose <see cref="ModelPickerState.Selected"/>.</summary>
    Pick,
}

/// <summary>A model in the picker's list.</summary>
public sealed record ModelPickerEntry(LocalModelProvider Provider, LocalModelInfo Model, bool Enabled, bool Current);

/// <summary>
/// The model picker (ModelBrowser in SessionOptionMenus.swift) without its elements: the provider
/// column, the search, the highlighted row and the keys.
/// </summary>
public sealed class ModelPickerState
{
    private readonly LocalModelsListResult? _catalog;
    private readonly string? _providerId;
    private readonly string? _modelId;
    private readonly bool _online;
    private readonly Func<LocalModelProvider, bool> _signedOut;
    private readonly bool _failed;
    private readonly HashSet<string> _shownAnyway = new(StringComparer.Ordinal);
    private List<ModelPickerEntry> _results = [];

    public ModelPickerState(LocalModelsListResult? catalog, string? providerId, string? modelId, bool isOnline = true,
        Func<LocalModelProvider, bool>? signedOut = null, bool failed = false)
    {
        _failed = failed;
        _catalog = catalog;
        _providerId = providerId;
        _modelId = modelId;
        _online = isOnline;
        _signedOut = signedOut ?? (_ => false);
        Open();
    }

    public IReadOnlyList<LocalModelProvider> Providers => _catalog is null ? [] : _catalog.Providers.ToArray();

    /// <summary>The picked provider's index; null for All Models.</summary>
    public int? Scope { get; private set; }

    public LocalModelProvider? ScopeProvider => Scope is { } i && i < Providers.Count ? Providers[i] : null;

    public string Query { get; private set; } = "";

    public int Cursor { get; private set; }

    public ModelPickerColumn Column { get; private set; } = ModelPickerColumn.Models;

    public IReadOnlyList<ModelPickerEntry> Results => _results;

    public ModelPickerEntry? Selected => Cursor >= 0 && Cursor < _results.Count && _results[Cursor].Enabled ? _results[Cursor] : null;

    public bool SignedOut(LocalModelProvider provider) => !_shownAnyway.Contains(provider.Key) && _signedOut(provider);

    public bool Unreachable(LocalModelProvider provider) => !_online && provider.Kind == LocalProviderKind.Pai;

    public bool Usable(LocalModelProvider provider) => provider.Available && !Unreachable(provider);

    public ModelPickerPane Pane
    {
        get
        {
            if (_catalog is null) return _failed ? ModelPickerPane.Failed : ModelPickerPane.Loading;
            if (Providers.Count == 0) return ModelPickerPane.Empty;
            if (ScopeProvider is { } p)
            {
                if (SignedOut(p)) return ModelPickerPane.SignIn;
                if (!Usable(p) && p.Models.IsEmpty) return ModelPickerPane.Unavailable;
            }
            if (_results.Count > 0) return ModelPickerPane.Models;
            return Query.Trim().Length == 0 && Providers.All(p => p.Models.IsEmpty) ? ModelPickerPane.Empty : ModelPickerPane.NoMatches;
        }
    }

    /// <summary>A fresh opening: the search cleared, on the current model. The session's own signed-out agent comes first.</summary>
    public void Open()
    {
        Query = "";
        Column = ModelPickerColumn.Models;
        var current = Providers.ToList().FindIndex(p => p.Id == _providerId);
        Scope = current >= 0 && SignedOut(Providers[current]) ? current : null;
        Filter();
        var at = _results.FindIndex(e => e.Current && e.Enabled);
        Cursor = at >= 0 ? at : FirstEnabled();
    }

    public void SetQuery(string query)
    {
        if (query == Query) return;
        Query = query;
        Column = ModelPickerColumn.Models;
        Filter();
        Cursor = FirstEnabled();
    }

    public void SetScope(int? scope)
    {
        Scope = scope is { } i && i >= 0 && i < Providers.Count ? i : null;
        Filter();
        var at = _results.FindIndex(e => e.Current && e.Enabled);
        Cursor = at >= 0 ? at : FirstEnabled();
    }

    /// <summary>Filters again (sign-ins changed), keeping the highlighted model when it is still listed.</summary>
    public void Reload()
    {
        var at = Cursor >= 0 && Cursor < _results.Count ? _results[Cursor] : null;
        Filter();
        var kept = at is null ? -1 : _results.FindIndex(e => e.Provider.Id == at.Provider.Id && e.Model.Id == at.Model.Id);
        Cursor = kept >= 0 ? kept : FirstEnabled();
    }

    public void ShowAnyway(LocalModelProvider provider)
    {
        _shownAnyway.Add(provider.Key);
        Filter();
        Cursor = FirstEnabled();
    }

    public ModelPickerKeyResult Key(ModelPickerKey key, bool caretAtStart = true, bool caretAtEnd = true)
    {
        switch (key)
        {
            case ModelPickerKey.Left:
                if (Column == ModelPickerColumn.Providers) return ModelPickerKeyResult.Handled;
                if (!caretAtStart) return ModelPickerKeyResult.PassThrough;
                Column = ModelPickerColumn.Providers;
                return ModelPickerKeyResult.Handled;
            case ModelPickerKey.Right:
                if (Column == ModelPickerColumn.Models) return ModelPickerKeyResult.PassThrough;
                Column = ModelPickerColumn.Models;
                return ModelPickerKeyResult.Handled;
            case ModelPickerKey.Up or ModelPickerKey.Down:
                var step = key == ModelPickerKey.Up ? -1 : 1;
                if (Column == ModelPickerColumn.Providers)
                {
                    // -1 is All Models.
                    var next = Math.Clamp((Scope ?? -1) + step, -1, Providers.Count - 1);
                    SetScope(next < 0 ? null : next);
                }
                else Move(step);
                return ModelPickerKeyResult.Handled;
            case ModelPickerKey.Enter:
                if (Column == ModelPickerColumn.Providers)
                {
                    Column = ModelPickerColumn.Models;
                    return ModelPickerKeyResult.Handled;
                }
                return Selected is null ? ModelPickerKeyResult.Handled : ModelPickerKeyResult.Pick;
            default:
                return ModelPickerKeyResult.PassThrough;
        }
    }

    private void Move(int step)
    {
        for (var i = Cursor + step; i >= 0 && i < _results.Count; i += step)
        {
            if (!_results[i].Enabled) continue;
            Cursor = i;
            return;
        }
    }

    private int FirstEnabled() => Math.Max(0, _results.FindIndex(e => e.Enabled));

    private void Filter()
    {
        var terms = Query.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        var results = new List<ModelPickerEntry>();
        for (var i = 0; i < Providers.Count; i++)
        {
            var provider = Providers[i];
            if (Scope is { } scope && scope != i || SignedOut(provider)) continue;
            var usable = Usable(provider);
            foreach (var model in provider.Models)
            {
                var text = $"{provider.Name} {provider.Id} {model.DisplayName} {model.Id}";
                if (!terms.All(t => text.Contains(t, StringComparison.OrdinalIgnoreCase))) continue;
                results.Add(new(provider, model, usable, provider.Id == _providerId && model.Id == _modelId));
            }
        }
        _results = results;
    }
}

/// <summary>Where the picker opens beside its button, and how big, without covering the window's title bar.</summary>
public static class ModelPickerPlacement
{
    public const double Width = 488;
    public const double ListHeight = 306;
    public const double TitleBar = 48;
    /// <summary>Search row, footer, dividers and the flyout's border.</summary>
    public const double Chrome = 100;

    public readonly record struct Result(bool Above, double Width, double ListHeight, double ProviderWidth);

    public static Result Place(double windowWidth, double windowHeight, double anchorTop, double anchorBottom)
    {
        var width = Math.Max(260, Math.Min(Width, windowWidth - 24));
        var above = anchorTop - TitleBar - 8;
        var below = windowHeight - anchorBottom - 8;
        var opensAbove = above >= ListHeight + Chrome || above >= below;
        var height = Math.Clamp((opensAbove ? above : below) - Chrome, 96, ListHeight);
        return new(opensAbove, width, height, width < 420 ? 124 : 161);
    }
}
