using System.Globalization;
using System.Text.Json;
using D1V.Core.Account;
using D1V.Core.Json;
using D1V.Core.Options;
using D1V.Core.Protocol;

namespace D1V.Core.Environments;

/// <summary>A cloud project a folder can be bound to.</summary>
public sealed record EnvironmentProject(string Id, string Name, string Summary = "", DateTimeOffset? UpdatedAt = null, string? DeviceTag = null)
{
    /// <summary>A device's default project belongs to the local agent, not to folders.</summary>
    public bool IsDeviceDefault => !string.IsNullOrEmpty(DeviceTag);

    internal static EnvironmentProject Read(JsonElement e) => new(
        Lenient.Str(e, "id") ?? "",
        Lenient.Str(e, "project_name") ?? "",
        Lenient.Str(e, "project_description") ?? "",
        DateTimeOffset.TryParse(Lenient.Str(e, "updated_at"), CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var at) ? at : null,
        Lenient.Str(e, "device_tag"));
}

/// <summary>A created project and the variables that came with it. The values are secrets; <see cref="ToString"/> shows names only.</summary>
public sealed record CreatedEnvironment(EnvironmentProject Project, ValueList<LocalEnvMergeVariable> Variables)
{
    public override string ToString() => $"CreatedEnvironment(project: {Project.Id}, variables: [{string.Join(", ", Variables.Select(v => v.Key))}])";
}

/// <summary>The backend calls of project environments.</summary>
public interface IProjectEnvironmentApi
{
    Task<IReadOnlyList<EnvironmentProject>> ListAsync(CancellationToken ct = default);

    /// <summary>Creates a project environment and waits for its services, which can take minutes.</summary>
    Task<CreatedEnvironment> CreateAsync(string name, IReadOnlySet<EnvironmentService> services, CancellationToken ct = default);

    /// <summary>The development variables of a project as <c>.env</c> text. Secret.</summary>
    Task<string> ExportAsync(string projectId, CancellationToken ct = default);
}

/// <summary>
/// <see cref="IProjectEnvironmentApi"/> over the signed-in <see cref="AccountApiClient"/>, so every
/// call shares its bearer token, 401 recovery and token refresh.
/// </summary>
public sealed class ProjectEnvironmentApi(AccountApiClient api) : IProjectEnvironmentApi
{
    public static readonly TimeSpan CreateTimeout = TimeSpan.FromSeconds(480);

    public async Task<IReadOnlyList<EnvironmentProject>> ListAsync(CancellationToken ct = default)
    {
        var payload = await api.RequestAsync(AccountHttpMethod.Get, "/api/projects", null, null, null, ct).ConfigureAwait(false);
        if (payload is not { ValueKind: JsonValueKind.Array } list) throw new AccountApiException(AccountErrorKind.Decoding, "");
        return list.EnumerateArray().Select(EnvironmentProject.Read).Where(p => p.Id.Length > 0).ToList();
    }

    public async Task<CreatedEnvironment> CreateAsync(string name, IReadOnlySet<EnvironmentService> services, CancellationToken ct = default)
    {
        var payload = await api.RequestAsync(AccountHttpMethod.Post, "/api/projects/create-with-integrations", null, CreateBody(name, services),
            CreateTimeout, ct).ConfigureAwait(false);
        if (payload is not { } data || Lenient.Obj(data, "project") is not { } p || EnvironmentProject.Read(p) is not { Id.Length: > 0 } project)
            throw new AccountApiException(AccountErrorKind.Decoding, "");
        var variables = new List<LocalEnvMergeVariable>();
        if (data.TryGetProperty("environment_variables", out var list) && list.ValueKind == JsonValueKind.Array)
            foreach (var item in list.EnumerateArray())
                if (Lenient.Str(item, "key") is { Length: > 0 } key && Lenient.Str(item, "value") is { } value)
                    variables.Add(new LocalEnvMergeVariable(key, value));
        return new CreatedEnvironment(project, variables.ToValueList());
    }

    public Task<string> ExportAsync(string projectId, CancellationToken ct = default) => api.ExportEnvAsync(projectId, ct);

    /// <summary>The fields the dashboard dialog and the Mac send (DevEnvironmentRequest).</summary>
    public static byte[] CreateBody(string name, IReadOnlySet<EnvironmentService> services)
    {
        var trimmed = name.Trim();
        using var stream = new MemoryStream();
        using (var w = new Utf8JsonWriter(stream))
        {
            w.WriteStartObject();
            w.WriteString("prompt", $"Create a minimal project environment named \"{trimmed}\" for securely managing project service credentials.");
            w.WriteString("project_name", trimmed);
            w.WriteString("project_kind", AccountProject.DevEnvironmentKind);
            w.WriteNumber("max_desc_len", 120);
            w.WriteString("template_repo", DevEnvironmentRequest.TemplateRepo);
            w.WriteBoolean("auto_deploy_on_execute", false);
            w.WriteBoolean("wait_for_integrations", true);
            w.WriteBoolean("enable_newapi", services.Contains(EnvironmentService.Pai));
            w.WriteBoolean("enable_storage", services.Contains(EnvironmentService.Storage));
            w.WriteBoolean("enable_pay", services.Contains(EnvironmentService.Payments));
            w.WriteBoolean("enable_database", services.Contains(EnvironmentService.Database));
            w.WriteBoolean("enable_resend", services.Contains(EnvironmentService.EmailLogin));
            w.WriteBoolean("enable_d1v_login", services.Contains(EnvironmentService.D1vLogin));
            w.WriteEndObject();
        }
        return stream.ToArray();
    }
}
