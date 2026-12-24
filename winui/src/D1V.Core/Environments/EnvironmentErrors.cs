using D1V.Core.Account;
using D1V.Core.Store;

namespace D1V.Core.Environments;

/// <summary>Failures as user text. Server and daemon messages name keys and projects, never values.</summary>
public static class EnvironmentErrors
{
    public static string Message(Exception error) => error switch
    {
        AccountApiException { Kind: AccountErrorKind.Unauthorized } => EnvironmentStrings.SignInAgain,
        AccountApiException { Kind: AccountErrorKind.Transport } => EnvironmentStrings.Unreachable,
        AccountApiException api => api.ServerMessage is { } message ? AccountRedactor.Redact(message) : EnvironmentStrings.ServerFailed,
        _ => AccountRedactor.Redact(LocalAgentStore.Message(error)),
    };

    internal static bool IsCancellation(Exception error, CancellationToken ct) =>
        ct.IsCancellationRequested || error is OperationCanceledException || error is AccountApiException { IsCancelled: true };
}
