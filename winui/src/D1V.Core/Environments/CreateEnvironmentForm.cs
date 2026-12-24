using System.ComponentModel;

namespace D1V.Core.Environments;

/// <summary>The state of the "Create Project Environment" dialog (CreateEnvironmentSheet in EnvironmentSheets.swift).</summary>
public sealed class CreateEnvironmentForm : INotifyPropertyChanged
{
    private readonly HashSet<EnvironmentService> _selected = [.. EnvironmentServices.All];
    private string _name;
    private string _query = "";

    /// <param name="folder">The session's folder; its name is the suggested project name.</param>
    public CreateEnvironmentForm(string? folder)
    {
        var last = Path.GetFileName((folder ?? "").TrimEnd('\\', '/'));
        _name = string.IsNullOrWhiteSpace(last) || last.EndsWith(':') ? EnvironmentStrings.DefaultProjectName : last;
    }

    public event PropertyChangedEventHandler? PropertyChanged;

    public string Name { get => _name; set { _name = value; Raise(); } }
    public string Query { get => _query; set { _query = value; Raise(); } }
    public IReadOnlySet<EnvironmentService> Selected => _selected;
    /// <summary>The services the search shows.</summary>
    public IReadOnlyList<EnvironmentService> Shown => EnvironmentServices.Matching(_query);
    public string CountText => EnvironmentStrings.SelectedCount(_selected.Count, EnvironmentServices.All.Count);
    public bool CanCreate => _name.Trim().Length > 0 && EnvironmentServices.IsValid(_selected);

    public bool IsOn(EnvironmentService service) => _selected.Contains(service);
    /// <summary>False for the last core service still on.</summary>
    public bool CanToggle(EnvironmentService service) => EnvironmentServices.CanDeselect(service, _selected);

    public void Set(EnvironmentService service, bool on)
    {
        if (on) _selected.Add(service);
        else if (CanToggle(service)) _selected.Remove(service);
        Raise();
    }

    private void Raise() => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(null));
}
