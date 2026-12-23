using D1V.Core.Protocol;

namespace D1V.Core.Store;

// Imported sessions and scheduled tasks on the store.
public sealed partial class LocalAgentStore
{
    private LocalSchedules? _schedules;

    /// <summary>The daemon's scheduled tasks, reloaded on every connection and on <c>schedules.changed</c>.</summary>
    public LocalSchedules Schedules => _schedules ??= new LocalSchedules(_client, _ui);

    /// <summary>
    /// Adds sessions an import created or changed to the sidebar, one by one like a fork: a whole
    /// reload would redraw the list under the open dialog.
    /// </summary>
    public async Task AdoptImportedAsync(IReadOnlyList<string> ids)
    {
        foreach (var id in ids)
        {
            try
            {
                var result = await OnUi(_client.GetSessionAsync(id));
                if (_directory.Upsert(result.Session)) _sessionsDirty = true;
            }
            catch (Exception) { }
        }
        RefreshDerived();
    }
}
