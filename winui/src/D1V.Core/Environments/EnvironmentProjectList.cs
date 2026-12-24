using System.ComponentModel;

namespace D1V.Core.Environments;

/// <summary>
/// The projects "Choose Environment…" offers (ProjectListStore.swift and the picker's filter):
/// most recently updated first, loaded once and on demand, the old list kept while a refresh runs
/// or fails. Lives on the UI thread.
/// </summary>
public sealed class EnvironmentProjectList(IProjectEnvironmentApi api) : INotifyPropertyChanged
{
    private List<EnvironmentProject> _all = [];
    private int _generation;

    public event PropertyChangedEventHandler? PropertyChanged;

    public IReadOnlyList<EnvironmentProject> All => _all;
    public bool IsLoading { get; private set; }
    public bool IsLoaded { get; private set; }
    /// <summary>Why the first load failed; null once there is a list to show.</summary>
    public string? Error { get; private set; }

    public async Task LoadAsync(bool force = false, CancellationToken ct = default)
    {
        if (IsLoading || (IsLoaded && !force)) return;
        var generation = _generation;
        IsLoading = true;
        Error = null;
        Raise();
        try
        {
            var list = await api.ListAsync(ct);
            if (generation != _generation) return;
            _all = Sorted(list);
            IsLoaded = true;
        }
        catch (Exception e)
        {
            if (generation == _generation && !IsLoaded && !EnvironmentErrors.IsCancellation(e, ct)) Error = EnvironmentErrors.Message(e);
        }
        finally
        {
            if (generation == _generation)
            {
                IsLoading = false;
                Raise();
            }
        }
    }

    /// <summary>The projects a folder can be bound to, filtered by name or summary. Device default projects are left out.</summary>
    public IReadOnlyList<EnvironmentProject> Search(string query) =>
        _all.Where(p => !p.IsDeviceDefault && TextSearch.Matches($"{p.Name} {p.Summary}", query)).ToList();

    /// <summary>What the picker says when <see cref="Search"/> is empty.</summary>
    public string EmptyMessage(string query) =>
        query.Length > 0 ? EnvironmentStrings.NoProjectsMatch(query)
        : IsLoading ? EnvironmentStrings.LoadingProjects
        : Error ?? EnvironmentStrings.NoProjects;

    public EnvironmentProject? Find(string? id) => _all.FirstOrDefault(p => p.Id == id);

    internal void Upsert(EnvironmentProject project)
    {
        _all = Sorted(_all.Where(p => p.Id != project.Id).Append(project));
        Raise();
    }

    /// <summary>Sign-out or account switch: forgets the list.</summary>
    public void Reset()
    {
        _generation++;
        _all = [];
        IsLoaded = IsLoading = false;
        Error = null;
        Raise();
    }

    private static List<EnvironmentProject> Sorted(IEnumerable<EnvironmentProject> list) =>
        list.OrderByDescending(p => p.UpdatedAt ?? DateTimeOffset.MinValue).ToList();

    private void Raise() => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(null));
}
