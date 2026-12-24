using D1V.Core.Json;
using D1V.Core.Protocol;
using D1V.Core.Store;

namespace D1V.Core.Environments;

/// <summary>
/// A folder's <c>.env</c>, as the local agent reads and writes it. The app never writes the file
/// itself: the daemon (the same code the Mac uses) keeps comments, order and line endings, refuses
/// a symlinked file, replaces the file atomically with an owner-only ACL, and keeps <c>.env</c> out
/// of git (<c>.git/info/exclude</c> unless an ignore file already covers it).
/// </summary>
public interface IEnvFileStore
{
    /// <summary>Key names only, never values.</summary>
    Task<LocalEnvStatus> StatusAsync(string folder);
    Task<LocalEnvMergeResult> MergeAsync(string folder, ValueList<LocalEnvMergeVariable> variables, LocalEnvMergeMode mode);
}

/// <summary><see cref="IEnvFileStore"/> through the local agent (<c>env.status</c>, <c>env.merge</c>).</summary>
public sealed class AgentEnvFileStore(LocalAgentStore store) : IEnvFileStore
{
    public Task<LocalEnvStatus> StatusAsync(string folder) => store.EnvStatusAsync(folder);

    public Task<LocalEnvMergeResult> MergeAsync(string folder, ValueList<LocalEnvMergeVariable> variables, LocalEnvMergeMode mode) =>
        store.MergeEnvAsync(folder, variables, mode);
}
