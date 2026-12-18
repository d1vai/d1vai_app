using System.ComponentModel;
using D1V.Core.Client;
using D1V.Core.Json;
using D1V.Core.Options;
using D1V.Core.Protocol;
using D1V.Core.Store;
using D1V.Workbench.Common;

namespace D1V.Workbench.Settings;

/// <summary>A provider in Settings: what the row shows.</summary>
public sealed record ProviderRow(LocalModelProvider Provider)
{
    public string Id => Provider.Key;
    public string Name => Provider.DisplayName;
    public bool IsDefault => Provider.IsDefault;
    public bool IsLocal => NewSession.LocalProviders.IsLocal(Provider);
    public KnownProvider? Known => Provider.BaseUrl is { } url ? KnownProvider.Match(url) : null;

    /// <summary>"api.openai.com · 12 models", or why it cannot be used.</summary>
    public string Subtitle
    {
        get
        {
            if (!Provider.Available && Provider.Reason is { Length: > 0 } reason) return reason;
            var host = Provider.BaseUrl is { } url ? KnownProvider.HostOf(url) ?? "" : "";
            var count = Provider.Models.Count == 1 ? ViewStrings.T("Providers_OneModel") : ViewStrings.TF("Providers_ModelCount", Provider.Models.Count);
            return host.Length == 0 ? count : host + " · " + count;
        }
    }
}

/// <summary>
/// Settings › Model Providers (ProvidersSettingsView.swift): the providers added with the user's
/// own key or running locally, one-click starts for Ollama, LM Studio and a server on the local
/// network, testing an address (providers.test lists its models), adding, editing and removing.
/// Keys go to the daemon and are never kept here.
/// </summary>
public sealed class ProvidersModel : INotifyPropertyChanged
{
    private readonly LocalAgentStore _store;

    public ProvidersModel(LocalAgentStore store) => _store = store;

    public event PropertyChangedEventHandler? PropertyChanged;

    public IReadOnlyList<ProviderRow> Providers { get; private set; } = [];
    public bool IsLoaded { get; private set; }
    /// <summary>The local agent predates provider management.</summary>
    public bool IsUnsupported { get; private set; }
    public string? LoadError { get; private set; }
    public bool IsConnected => _store.Connection.IsConnected;

    /// <summary>Ollama and LM Studio: models that run on this PC.</summary>
    public static IReadOnlyList<KnownProvider> OnThisPc => KnownProvider.All.Where(p => p.IsLocal).ToList();

    /// <summary>Filled into the address of a LAN server, for the user to complete.</summary>
    public const string LanExample = "http://192.168.";

    public async Task ReloadAsync()
    {
        if (!_store.Connection.IsConnected) return;
        try
        {
            var catalog = await _store.Client.ListModelsAsync(null);
            var profiles = catalog.Providers.Where(p => p.Kind == LocalProviderKind.Profile).ToList();
            Providers = profiles.Select(p => new ProviderRow(p)).ToList();
            IsUnsupported = profiles.Count > 0 && profiles.All(p => p.BaseUrl is null);
            LoadError = null;
        }
        catch (Exception e)
        {
            if (e.IsMethodNotFound()) IsUnsupported = true;
            else LoadError = LocalAgentStore.Message(e);
        }
        IsLoaded = true;
        Raise();
    }

    /// <summary>A draft for a one-click start (Ollama, LM Studio) or the LAN example.</summary>
    public static ProviderDraft DraftFor(KnownProvider? known)
    {
        var draft = new ProviderDraft();
        if (known is not null) draft.Apply(known);
        else draft.Address = LanExample;
        return draft;
    }

    public async Task<LocalProvidersTestResult> TestAsync(ProviderDraft draft)
    {
        if (draft.TestParams() is not { } parameters) return new LocalProvidersTestResult(false, ValueList<LocalModelInfo>.Empty, Error: ViewStrings.T("Providers_EnterAddress"));
        try { return await _store.Client.TestProviderAsync(parameters); }
        catch (Exception e) when (e.IsMethodNotFound())
        {
            return new LocalProvidersTestResult(false, ValueList<LocalModelInfo>.Empty, Error: ViewStrings.T("Providers_UpdateToTest"));
        }
        catch (Exception e)
        {
            return new LocalProvidersTestResult(false, ValueList<LocalModelInfo>.Empty, Error: LocalAgentStore.Message(e));
        }
    }

    /// <summary>Saves the draft; null on success, else why it failed.</summary>
    public async Task<string?> SaveAsync(ProviderDraft draft)
    {
        if (draft.SaveParams() is not { } parameters) return ViewStrings.T("Providers_EnterAddress");
        try
        {
            await _store.Client.SaveProviderAsync(parameters);
            await ReloadAsync();
            // The New Session page and the composers read the catalogues again.
            foreach (var folder in _store.ModelCatalogs.Keys.ToList()) _ = _store.LoadCatalogAsync(folder.Length == 0 ? null : folder, force: true);
            return null;
        }
        catch (Exception e) when (e.IsMethodNotFound()) { return ViewStrings.T("Providers_UpdateToAdd"); }
        catch (Exception e) { return LocalAgentStore.Message(e); }
    }

    public async Task RemoveAsync(ProviderRow row)
    {
        if (row.Provider.Id is not { } id) return;
        try
        {
            await _store.Client.RemoveProviderAsync(id);
            LoadError = null;
        }
        catch (Exception e) when (e.IsMethodNotFound()) { IsUnsupported = true; }
        catch (Exception e) { LoadError = LocalAgentStore.Message(e); }
        await ReloadAsync();
    }

    /// <summary>"Connected · 12 models", or the error.</summary>
    public static string TestSummary(LocalProvidersTestResult result) =>
        result.Ok
            ? result.Models.IsEmpty ? ViewStrings.T("Providers_Connected") : result.Models.Count == 1 ? ViewStrings.T("Providers_ConnectedOneModel") : ViewStrings.TF("Providers_ConnectedModels", result.Models.Count)
            : result.Error ?? ViewStrings.T("Providers_CouldNotConnect");

    /// <summary>The first models of a successful test ("a, b, c, …").</summary>
    public static string TestModels(LocalProvidersTestResult result) =>
        string.Join(", ", result.Models.Take(8).Select(m => m.Id)) + (result.Models.Count > 8 ? ", …" : "");

    public static string ProtocolTitle(LocalProviderProtocolChoice value) => value switch
    {
        LocalProviderProtocolChoice.Chat => ViewStrings.T("Protocol_Chat"),
        LocalProviderProtocolChoice.Responses => ViewStrings.T("Protocol_Responses"),
        LocalProviderProtocolChoice.Anthropic => ViewStrings.T("Protocol_Anthropic"),
        _ => ViewStrings.T("Protocol_Auto"),
    };

    /// <summary>What the key field says: kept when editing, not needed for Ollama, optional on the LAN.</summary>
    public static string KeyPrompt(ProviderDraft draft) =>
        draft.IsEditing ? ViewStrings.T("Providers_KeyKeep")
        : draft.IsLocal ? ViewStrings.T("Providers_KeyNotNeeded")
        : draft.IsOnLocalNetwork ? ViewStrings.T("Providers_KeyOptional")
        : ViewStrings.T("Providers_KeyPaste");

    private void Raise() => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(null));
}

/// <summary>A remembered "Allow always" answer, as the permissions list shows it.</summary>
public sealed record GrantRow(LocalGrant Grant, string Folder, string Scope)
{
    public string Id => Grant.Id;
}

/// <summary>Settings › Permissions: the "Allow always" grants the daemon keeps, each revocable.</summary>
public sealed class GrantsModel(LocalAgentStore store) : INotifyPropertyChanged
{
    public event PropertyChangedEventHandler? PropertyChanged;

    public IReadOnlyList<GrantRow> Grants { get; private set; } = [];
    public bool IsLoaded { get; private set; }
    public string? Error { get; private set; }

    public async Task ReloadAsync()
    {
        if (!store.Connection.IsConnected) return;
        try
        {
            var grants = await store.Client.ListGrantsAsync();
            Grants = grants.OrderBy(g => g.Cwd, StringComparer.OrdinalIgnoreCase).ThenBy(g => g.Tool, StringComparer.Ordinal)
                .Select(g => new GrantRow(g, g.Cwd, g.SessionId is { } sid
                    ? ViewStrings.TF("Grants_ScopeSession", LocalAgentStyleTitle(sid))
                    : ViewStrings.T("Grants_ScopeFolder")))
                .ToList();
            Error = null;
        }
        catch (Exception e)
        {
            Error = LocalAgentStore.Message(e);
        }
        IsLoaded = true;
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(null));
    }

    private string LocalAgentStyleTitle(string sessionId) => Core.Workbench.TaskBoardModel.SessionTitle(sessionId, store.Session(sessionId));

    public async Task RevokeAsync(GrantRow row)
    {
        try { await store.Client.RevokeGrantAsync(row.Id); }
        catch (Exception e) { Error = LocalAgentStore.Message(e); }
        await ReloadAsync();
    }

    /// <summary>"Bash: npm test*" — the tool and what it allows.</summary>
    public static string Describe(LocalGrant grant) => grant.Pattern.Length == 0 ? grant.Tool : grant.Tool + ": " + grant.Pattern;
}
