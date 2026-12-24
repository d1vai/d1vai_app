using D1V.Core.Json;
using D1V.Core.Options;
using D1V.Core.Protocol;

namespace D1V.Core.Environments;

/// <summary>What a folder's session uses for its D1V environment (NewSessionEnvironmentChoice in NewSessionModel.swift).</summary>
public enum SessionEnvironmentKind
{
    /// <summary>The folder's own <c>.env</c> (bound to a project, or holding a PAI key).</summary>
    Folder,
    /// <summary>A new project environment, created when the session starts.</summary>
    CreateNew,
    /// <summary>An existing cloud project, bound when the user keeps it or starts the session.</summary>
    Existing,
    /// <summary>No environment: the account's default environment or a provider profile stands in.</summary>
    None,
}

public sealed record SessionEnvironmentChoice(SessionEnvironmentKind Kind, EnvironmentProject? Project = null)
{
    public static readonly SessionEnvironmentChoice Folder = new(SessionEnvironmentKind.Folder);
    public static readonly SessionEnvironmentChoice CreateNew = new(SessionEnvironmentKind.CreateNew);
    public static readonly SessionEnvironmentChoice WithoutEnvironment = new(SessionEnvironmentKind.None);
    public static SessionEnvironmentChoice Existing(EnvironmentProject project) => new(SessionEnvironmentKind.Existing, project);
}

/// <summary>What has to happen to the folder's environment before the session starts.</summary>
public enum SessionStartStep { None, Create, Bind }

public static class SessionEnvironmentRules
{
    public static bool HasOwnEnvironment(LocalEnvStatus env) => env.EnvFile && (env.IsBound || env.HasPaiKey);

    /// <summary>A folder with its own environment keeps it; any other is offered a new one, unless the cloud is unavailable.</summary>
    public static SessionEnvironmentChoice DefaultChoice(LocalEnvStatus env, bool cloudAvailable) =>
        HasOwnEnvironment(env) ? SessionEnvironmentChoice.Folder
        : cloudAvailable ? SessionEnvironmentChoice.CreateNew
        : SessionEnvironmentChoice.WithoutEnvironment;
}

/// <summary>
/// Cloud variables waiting for the user to choose how they go into a folder's existing <c>.env</c>.
/// In memory only; the values are never shown, and <see cref="ToString"/> names keys only.
/// </summary>
public sealed class PendingEnvMerge
{
    internal PendingEnvMerge(string folder, string projectId, string projectName, ValueList<LocalEnvMergeVariable> variables,
        ValueList<string> existingKeys)
    {
        Folder = folder;
        ProjectId = projectId;
        ProjectName = projectName;
        Variables = variables;
        ExistingKeys = existingKeys;
    }

    public string Folder { get; }
    public string ProjectId { get; }
    public string ProjectName { get; }
    public ValueList<string> ExistingKeys { get; }
    internal ValueList<LocalEnvMergeVariable> Variables { get; }

    public EnvMergePreview Preview(LocalEnvMergeMode mode) => EnvMergePreview.Make(ExistingKeys, Variables.Select(v => v.Key), mode);

    public override string ToString() => $"PendingEnvMerge(project: {ProjectId}, keys: [{string.Join(", ", Variables.Select(v => v.Key))}])";
}

public enum EnvironmentOutcomeKind
{
    /// <summary>The variables are in <c>.env</c>.</summary>
    Written,
    /// <summary>The folder has a <c>.env</c>: ask with <see cref="SessionEnvironmentModel.PendingMerge"/>.</summary>
    NeedsMergeChoice,
    /// <summary>See <see cref="SessionEnvironmentModel.Error"/>; <c>.env</c> is unchanged.</summary>
    Failed,
    Cancelled,
    /// <summary>Nothing to do (other work is running, or no folder).</summary>
    Ignored,
}

/// <summary>The result of an environment step; <see cref="StartSession"/> is true when the caller now starts the session.</summary>
public sealed record EnvironmentOutcome(EnvironmentOutcomeKind Kind, bool StartSession = false);
