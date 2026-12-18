using System.Text.Json;
using D1V.Core.Json;
using D1V.Core.Localization;
using D1V.Core.Protocol;
using D1V.Core.Workbench;

namespace D1V.Core.Options;

// The pure rules the New Session page and the composer share (the logic half of
// LocalSessionOptions.swift; its wire types live in Protocol/LocalOptionsProtocol.cs):
// permission-mode memory, model memory, folder defaults, what blocks Send, the merge preview.

// MARK: - Permission modes

public static class PermissionPresets
{
    /// <summary>The modes offered in menus, in menu order.</summary>
    public static readonly ValueList<LocalPermissionPreset> Offered =
        [LocalPermissionPreset.ReadOnly, LocalPermissionPreset.Ask, LocalPermissionPreset.AcceptEdits, LocalPermissionPreset.FullAccess];

    /// <summary>The order "Cycle Permission Mode" goes through, starting from the default.</summary>
    public static readonly ValueList<LocalPermissionPreset> Cycle =
        [LocalPermissionPreset.Ask, LocalPermissionPreset.AcceptEdits, LocalPermissionPreset.FullAccess, LocalPermissionPreset.ReadOnly];

    /// <summary>
    /// The next mode in <see cref="Cycle"/> (Ask after an unknown one). Bypass Permissions is
    /// skipped until the user has accepted it once from a menu, so cycling never turns it on unconfirmed.
    /// </summary>
    public static LocalPermissionPreset Next(this LocalPermissionPreset preset, bool bypassAllowed)
    {
        var order = bypassAllowed ? Cycle.ToArray() : Cycle.Where(p => p != LocalPermissionPreset.FullAccess).ToArray();
        var index = Array.IndexOf(order, preset);
        return index < 0 ? LocalPermissionPreset.Ask : order[(index + 1) % order.Length];
    }

    /// <summary>The wire name of a preset ("full_access"), as stored in the settings.</summary>
    public static string WireName(this LocalPermissionPreset preset) => EnumMap<LocalPermissionPreset>.Instance.Name(preset);
}

/// <summary>What picking a permission mode leads to.</summary>
public sealed record PermissionPresetOutcome(LocalPermissionPreset? Applied)
{
    /// <summary>Bypass Permissions picked before it was ever accepted: confirm first, then <see cref="PermissionPresetMemory.ConfirmBypass"/>.</summary>
    public static readonly PermissionPresetOutcome ConfirmBypass = new((LocalPermissionPreset?)null);

    public static PermissionPresetOutcome Apply(LocalPermissionPreset preset) => new(preset);

    public bool NeedsConfirmation => Applied is null;
}

/// <summary>
/// What the app remembers about permission modes: whether the user has accepted Bypass
/// Permissions once (then it is never asked again), and the mode new sessions start in, which
/// is the last mode the user explicitly chose for a new session.
/// </summary>
public sealed class PermissionPresetMemory(ISettingsStore settings)
{
    public const string BypassAcceptedKey = "localWorkbench.bypassPermissionsAccepted";
    public const string DefaultPresetKey = "localWorkbench.defaultPreset";
    public const string SystemAccessOfferedKey = "localWorkbench.bypassSystemAccessOffered";

    /// <summary>
    /// Raised (on the caller's thread) each time Bypass Permissions is put into effect; the sender
    /// is the memory that raised it. The Swift app posts a notification for this.
    /// </summary>
    public static event EventHandler? BypassChosen;

    public bool BypassAccepted => settings.GetBool(BypassAcceptedKey);

    /// <summary>The mode a new session starts in.</summary>
    public LocalPermissionPreset DefaultPreset
    {
        get
        {
            if (settings.Get(DefaultPresetKey) is not { } raw) return LocalPermissionPreset.Ask;
            var preset = EnumMap<LocalPermissionPreset>.Instance.Parse(raw);
            if (preset == LocalPermissionPreset.Unknown) return LocalPermissionPreset.Ask;
            // A stored Bypass without the acceptance (an edited settings file) falls back to Ask.
            if (preset == LocalPermissionPreset.FullAccess && !BypassAccepted) return LocalPermissionPreset.Ask;
            return preset;
        }
    }

    /// <summary>Picking <paramref name="preset"/> for a session. For a new session an applied pick becomes the default.</summary>
    public PermissionPresetOutcome Choose(LocalPermissionPreset preset, bool forNewSession)
    {
        if (preset == LocalPermissionPreset.FullAccess && !BypassAccepted) return PermissionPresetOutcome.ConfirmBypass;
        if (forNewSession) settings.Set(DefaultPresetKey, preset.WireName());
        if (preset == LocalPermissionPreset.FullAccess) BypassChosen?.Invoke(this, EventArgs.Empty);
        return PermissionPresetOutcome.Apply(preset);
    }

    /// <summary>
    /// True the first time it is called: Bypass Permissions offers the system permissions it
    /// works best with once, not on every switch.
    /// </summary>
    public bool TakeSystemAccessOffer()
    {
        if (settings.GetBool(SystemAccessOfferedKey)) return false;
        settings.SetBool(SystemAccessOfferedKey, true);
        return true;
    }

    /// <summary>The user confirmed Bypass Permissions: never ask again, and new sessions start in it.</summary>
    public void ConfirmBypass()
    {
        settings.SetBool(BypassAcceptedKey, true);
        settings.Set(DefaultPresetKey, LocalPermissionPreset.FullAccess.WireName());
        BypassChosen?.Invoke(this, EventArgs.Empty);
    }
}

// MARK: - Model choice

/// <summary>A provider, model and effort. A null provider is the folder's PAI key.</summary>
public sealed record LocalModelChoice(string? Provider, string Model, LocalEffort? Effort = null)
{
    public string ProviderKey => Provider ?? "";
}

/// <summary>The last model and effort per provider, and the last provider used.</summary>
public sealed class ModelChoiceMemory(ISettingsStore settings)
{
    public const string ChoicesKey = "localWorkbench.modelChoices";
    public const string LastProviderKey = "localWorkbench.lastProvider";

    private readonly record struct Stored(string Model, LocalEffort? Effort);

    /// <summary>The stored choices: <c>{"&lt;provider key&gt;": {"model": "…", "effort": "high"}}</c>; anything unreadable is none.</summary>
    private Dictionary<string, Stored> ReadStored()
    {
        var result = new Dictionary<string, Stored>(StringComparer.Ordinal);
        if (settings.Get(ChoicesKey) is not { Length: > 0 } json) return result;
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (doc.RootElement.ValueKind != JsonValueKind.Object) return result;
            foreach (var property in doc.RootElement.EnumerateObject())
            {
                var e = property.Value;
                if (e.ValueKind != JsonValueKind.Object) return [];
                result[property.Name] = new Stored(e.Str("model"), e.OptEnum<LocalEffort>("effort"));
            }
        }
        catch (Exception ex) when (ex is JsonException or WireFormatException)
        {
            return [];
        }
        return result;
    }

    /// <summary>The provider key ("" for PAI) of the last choice, if any.</summary>
    public string? LastProvider => settings.Get(LastProviderKey);

    public LocalModelChoice? Last(string providerKey) =>
        ReadStored().TryGetValue(providerKey, out var stored)
            ? new LocalModelChoice(providerKey.Length == 0 ? null : providerKey, stored.Model, stored.Effort)
            : null;

    public void Remember(LocalModelChoice choice)
    {
        var all = ReadStored();
        all[choice.ProviderKey] = new Stored(choice.Model, choice.Effort);
        settings.Set(ChoicesKey, Wire.Write(w =>
        {
            w.WriteStartObject();
            foreach (var (key, value) in all.OrderBy(p => p.Key, StringComparer.Ordinal))
            {
                w.WritePropertyName(key);
                w.WriteStartObject();
                w.WriteString("model", value.Model);
                w.OptEnum("effort", value.Effort);
                w.WriteEndObject();
            }
            w.WriteEndObject();
        }));
        settings.Set(LastProviderKey, choice.ProviderKey);
    }

    /// <summary>
    /// The choice a new session starts with: the last provider used (when it is still listed and
    /// available) with its last model, else the daemon's default, else the first available model.
    /// </summary>
    public LocalModelChoice? InitialChoice(LocalModelsListResult catalog)
    {
        if (LastProvider is { } key && catalog.Providers.FirstOrDefault(p => p.Key == key) is { Available: true } last
            && Choice(last, catalog) is { } remembered)
            return remembered;
        if (catalog.Default is { } fallback && catalog.Provider(fallback.Provider) is { Available: true } provider)
            return WithEffort(new LocalModelChoice(fallback.Provider, fallback.Model), provider.Model(fallback.Model), Last(provider.Key));
        if (catalog.Providers.FirstOrDefault(p => p.Available && !p.Models.IsEmpty) is { } first && Choice(first, catalog) is { } choice)
            return choice;
        // Nothing usable: keep the daemon's default so the page can say why it cannot be used.
        return catalog.Default is { } d ? new LocalModelChoice(d.Provider, d.Model) : null;
    }

    /// <summary>A model of <paramref name="provider"/>: the remembered one if still listed, else the default, else the first.</summary>
    public LocalModelChoice? Choice(LocalModelProvider provider, LocalModelsListResult catalog)
    {
        var remembered = Last(provider.Key);
        var model = (remembered is null ? null : provider.Model(remembered.Model))
            ?? (catalog.Default is { } d && d.Provider == provider.Id ? provider.Model(d.Model) : null)
            ?? provider.Models.FirstOrDefault();
        if (model is null) return null;
        return WithEffort(new LocalModelChoice(provider.Id, model.Id), model, remembered);
    }

    /// <summary>Picking <paramref name="model"/> of <paramref name="provider"/>: keeps the current effort when the model supports one.</summary>
    public LocalModelChoice Pick(LocalModelInfo model, LocalModelProvider provider, LocalEffort? current) =>
        WithEffort(new LocalModelChoice(provider.Id, model.Id, current), model, Last(provider.Key));

    /// <summary>Sets the effort the model allows: null when it has none, else the given one, the remembered one, or Medium.</summary>
    internal static LocalModelChoice WithEffort(LocalModelChoice choice, LocalModelInfo? model, LocalModelChoice? remembered)
    {
        if (model?.SupportsEffort != true) return choice with { Effort = null };
        LocalEffort? effort = new[] { choice.Effort, remembered?.Effort }.FirstOrDefault(e => e is { } v && v != LocalEffort.Unknown);
        return choice with { Effort = effort ?? LocalEffort.Medium };
    }
}

public static class LocalEffortTitles
{
    /// <summary>The efforts offered in menus.</summary>
    public static readonly ValueList<LocalEffort> Offered = [LocalEffort.Low, LocalEffort.Medium, LocalEffort.High];

    public static string Title(this LocalEffort effort) => effort switch
    {
        LocalEffort.Low => L.T("Low"),
        LocalEffort.Medium => L.T("Medium"),
        LocalEffort.High => L.T("High"),
        _ => L.T("Default"),
    };
}

// MARK: - Folders

/// <summary>Folder rules of the New Session page.</summary>
public static class NewSessionFolders
{
    /// <summary>
    /// Recent folders, most recent first and without duplicates: the stored recents, then the
    /// folders of sessions by last activity. Folders that no longer exist are left out.
    /// </summary>
    public static ValueList<string> Recents(IEnumerable<string> stored, IEnumerable<LocalSessionInfo> sessions, Func<string, bool> exists, int limit = 10)
    {
        var fromSessions = sessions.OrderByDescending(s => s.UpdatedAt).Select(s => s.Folder);
        // C:\Proj and c:/proj\ are one folder on Windows.
        var seen = new HashSet<string>(WorkbenchPaths.FolderComparer);
        var result = new List<string>();
        foreach (var path in stored.Concat(fromSessions))
        {
            var normalized = Normalize(path);
            if (normalized.Length == 0 || !seen.Add(normalized) || !exists(normalized)) continue;
            result.Add(normalized);
            if (result.Count == limit) break;
        }
        return result;
    }

    /// <summary>
    /// The folder the page starts with: the one asked for, else the last used one, else the
    /// selected session's project folder, else the most recently active session's.
    /// </summary>
    public static string? Initial(string? requested, string? lastUsed, LocalSessionInfo? selectedSession, IEnumerable<LocalSessionInfo> sessions)
    {
        if (requested is not null) return Normalize(requested);
        if (lastUsed is not null) return Normalize(lastUsed);
        if (selectedSession is not null) return Normalize(selectedSession.Folder);
        LocalSessionInfo? latest = null;
        foreach (var session in sessions)
            if (latest is null || session.UpdatedAt > latest.UpdatedAt) latest = session;
        return latest is null ? null : Normalize(latest.Folder);
    }

    /// <summary>
    /// True when <paramref name="path"/> is inside a git repository: a <c>.git</c> entry in it or a
    /// parent folder, or a session in that folder that reports a branch. <paramref name="fileExists"/>
    /// defaults to the file system (a file or a folder: a worktree's <c>.git</c> is a file).
    /// </summary>
    public static bool IsGitRepository(string path, IEnumerable<LocalSessionInfo>? sessions = null, Func<string, bool>? fileExists = null)
    {
        fileExists ??= p => File.Exists(p) || Directory.Exists(p);
        var folder = Normalize(path);
        if (folder.Length == 0) return false;
        if (sessions?.Any(s => Normalize(s.Folder) == folder && s.Branch is not null) == true) return true;
        var current = folder;
        while (true)
        {
            if (fileExists(WorkbenchPaths.Append(current, ".git"))) return true;
            var parent = WorkbenchPaths.Parent(current);
            if (parent == current || parent.Length == 0) return false;
            current = parent;
        }
    }

    /// <summary>A path without surrounding white space or a trailing separator (except a root).</summary>
    public static string Normalize(string path) => WorkbenchPaths.TrimTrailingSeparators(path.Trim());
}

// MARK: - Send

public enum NewSessionBlockerKind
{
    Sending,
    NotConnected,
    NoFolder,
    /// <summary>The model needs the folder's PAI key and the folder has no D1V environment.</summary>
    NoEnvironment,
    ProviderUnavailable,
    WorktreeNeedsGit,
    EmptyText,
}

/// <summary>Why Send is disabled on the New Session page. <c>Name</c>/<c>Reason</c> only for ProviderUnavailable.</summary>
public sealed record NewSessionBlocker(NewSessionBlockerKind Kind, string? Name = null, string? Reason = null)
{
    public static readonly NewSessionBlocker Sending = new(NewSessionBlockerKind.Sending);
    public static readonly NewSessionBlocker NotConnected = new(NewSessionBlockerKind.NotConnected);
    public static readonly NewSessionBlocker NoFolder = new(NewSessionBlockerKind.NoFolder);
    public static readonly NewSessionBlocker NoEnvironment = new(NewSessionBlockerKind.NoEnvironment);
    public static readonly NewSessionBlocker WorktreeNeedsGit = new(NewSessionBlockerKind.WorktreeNeedsGit);
    public static readonly NewSessionBlocker EmptyText = new(NewSessionBlockerKind.EmptyText);

    public static NewSessionBlocker ProviderUnavailable(string name, string? reason) => new(NewSessionBlockerKind.ProviderUnavailable, name, reason);

    public string Message => Kind switch
    {
        NewSessionBlockerKind.Sending => L.T("Starting the session…"),
        NewSessionBlockerKind.NotConnected => L.T("The local agent is not connected."),
        NewSessionBlockerKind.NoFolder => L.T("Choose a folder for the session."),
        NewSessionBlockerKind.NoEnvironment =>
            L.T("This folder has no D1V environment. Choose or create an environment, or pick a provider profile in the model menu."),
        NewSessionBlockerKind.ProviderUnavailable when !string.IsNullOrEmpty(Reason) => L.T("{0} is unavailable: {1}", Name, Reason),
        NewSessionBlockerKind.ProviderUnavailable => L.T("{0} is unavailable. Pick another model.", Name),
        NewSessionBlockerKind.WorktreeNeedsGit => L.T("A worktree needs a git repository."),
        _ => L.T("Describe a task to start."),
    };
}

/// <summary>What the page knows when it decides whether Send works.</summary>
public sealed record NewSessionDraftState
{
    public required bool IsConnected { get; init; }
    public bool IsSending { get; init; }
    public string? Folder { get; init; }
    public string Text { get; init; } = "";
    /// <summary>Null when the daemon cannot say (an older daemon, or not read yet).</summary>
    public LocalEnvStatus? Env { get; init; }
    /// <summary>The chosen provider, when the daemon lists models.</summary>
    public LocalModelProvider? Provider { get; init; }
    public bool Worktree { get; init; }
    public bool IsGitRepository { get; init; }
    /// <summary>The first message has attachments, so it may go without text.</summary>
    public bool HasAttachments { get; init; }

    /// <summary>The first thing that keeps Send disabled, or null when the session can start.</summary>
    public NewSessionBlocker? Blocker
    {
        get
        {
            if (IsSending) return NewSessionBlocker.Sending;
            if (!IsConnected) return NewSessionBlocker.NotConnected;
            if (string.IsNullOrEmpty(Folder)) return NewSessionBlocker.NoFolder;
            if (Provider is { } provider)
            {
                // The account's default environment stands in for a folder without a key.
                if (provider.IsPai && !provider.AccountDefault && Env is { HasPaiKey: false }) return NewSessionBlocker.NoEnvironment;
                if (!provider.Available) return NewSessionBlocker.ProviderUnavailable(provider.Name, provider.Reason);
            }
            else if (Env is { HasPaiKey: false })
            {
                // No model list (older daemon): the session would use the folder's PAI key.
                return NewSessionBlocker.NoEnvironment;
            }
            if (Worktree && !IsGitRepository) return NewSessionBlocker.WorktreeNeedsGit;
            if (Text.Trim().Length == 0 && !HasAttachments) return NewSessionBlocker.EmptyText;
            return null;
        }
    }
}

// MARK: - Environment merge

/// <summary>
/// Key names env.merge would add, replace and keep, shown before merging. Never values.
/// Only names are known beforehand, so this is the likely outcome: with fill, a key the file
/// already has stays as it is unless its value is empty (then the daemon fills it and reports it
/// as replaced); with replace, a key the file has is overwritten unless the value is the same
/// (then the daemon reports it as kept).
/// </summary>
public sealed record EnvMergePreview(ValueList<string> Added, ValueList<string> Replaced, ValueList<string> Kept)
{
    public EnvMergePreview() : this(ValueList<string>.Empty, ValueList<string>.Empty, ValueList<string>.Empty) { }

    /// <summary><paramref name="existing"/>: keys of the folder's .env; <paramref name="incoming"/>: keys of the cloud environment.</summary>
    public static EnvMergePreview Make(IEnumerable<string> existing, IEnumerable<string> incoming, LocalEnvMergeMode mode)
    {
        var existingKeys = Unique(existing);
        var existingSet = new HashSet<string>(existingKeys, StringComparer.Ordinal);
        var incomingKeys = Unique(incoming);
        var added = incomingKeys.Where(k => !existingSet.Contains(k)).ToValueList();
        if (mode == LocalEnvMergeMode.Replace)
        {
            var incomingSet = new HashSet<string>(incomingKeys, StringComparer.Ordinal);
            return new EnvMergePreview(added, incomingKeys.Where(existingSet.Contains).ToValueList(),
                existingKeys.Where(k => !incomingSet.Contains(k)).ToValueList());
        }
        return new EnvMergePreview(added, ValueList<string>.Empty, existingKeys.ToValueList());
    }

    private static List<string> Unique(IEnumerable<string> keys)
    {
        var seen = new HashSet<string>(StringComparer.Ordinal);
        return keys.Where(seen.Add).ToList();
    }
}

/// <summary>
/// Turns a project's exported .env text into merge variables. Adds D1V_PROJECT_ID when the
/// export does not carry it, so the folder reads as bound afterwards.
/// </summary>
public static class CloudEnvironmentVariables
{
    public const string ProjectIdKey = "D1V_PROJECT_ID";

    public static ValueList<LocalEnvMergeVariable> FromExport(string text, string projectId) =>
        Variables(DotEnv.Parse(text).Select(e => new LocalEnvMergeVariable(e.Key, e.Value)), projectId);

    public static ValueList<LocalEnvMergeVariable> Variables(IEnumerable<LocalEnvMergeVariable> list, string projectId)
    {
        var result = new List<LocalEnvMergeVariable>();
        var index = new Dictionary<string, int>(StringComparer.Ordinal);
        foreach (var variable in list)
        {
            if (variable.Key.Length == 0) continue;
            if (index.TryGetValue(variable.Key, out var existing)) result[existing] = variable;
            else
            {
                index[variable.Key] = result.Count;
                result.Add(variable);
            }
        }
        if (!index.ContainsKey(ProjectIdKey) && projectId.Length > 0) result.Add(new LocalEnvMergeVariable(ProjectIdKey, projectId));
        return result;
    }
}
