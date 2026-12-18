using System.Security.Cryptography;
using System.Text;
using D1V.Core.Account;

namespace D1V.Platform.Auth;

/// <summary>
/// The account token for this Windows user only (the Mac keeps it in the Keychain): DPAPI with
/// <see cref="DataProtectionScope.CurrentUser"/> and an app-specific entropy, in one file under
/// <c>%LOCALAPPDATA%\D1V\secrets</c>. Another user, or the same file copied to another PC, cannot
/// decrypt it (it then reads as signed out). Writes are atomic (temp file + replace).
/// The token is never logged and never put in settings, command lines or crash reports.
/// </summary>
public sealed class ProtectedTokenStore : IAccountTokenStore
{
    public const string FileName = "account-session.bin";
    private static readonly byte[] Entropy = Encoding.UTF8.GetBytes("ai.d1v.windows.account-token.v1");
    private readonly string _directory;
    private readonly object _gate = new();

    public ProtectedTokenStore(string directory) => _directory = directory;

    public string FilePath => Path.Combine(_directory, FileName);

    public string? Read()
    {
        lock (_gate)
        {
            if (!File.Exists(FilePath)) return null;
            try
            {
                var plain = ProtectedData.Unprotect(File.ReadAllBytes(FilePath), Entropy, DataProtectionScope.CurrentUser);
                try { return Encoding.UTF8.GetString(plain); }
                finally { CryptographicOperations.ZeroMemory(plain); }
            }
            catch (Exception e) when (e is CryptographicException or IOException or UnauthorizedAccessException)
            {
                return null;
            }
        }
    }

    public void Write(string token)
    {
        lock (_gate)
        {
            Directory.CreateDirectory(_directory);
            var plain = Encoding.UTF8.GetBytes(token);
            byte[] sealedBytes;
            try { sealedBytes = ProtectedData.Protect(plain, Entropy, DataProtectionScope.CurrentUser); }
            finally { CryptographicOperations.ZeroMemory(plain); }
            var temp = FilePath + ".tmp";
            File.WriteAllBytes(temp, sealedBytes);
            File.Move(temp, FilePath, overwrite: true);
        }
    }

    public void Delete()
    {
        lock (_gate)
        {
            try { File.Delete(FilePath); } catch (DirectoryNotFoundException) { }
            try { File.Delete(FilePath + ".tmp"); } catch (DirectoryNotFoundException) { }
        }
    }

    public override string ToString() => "ProtectedTokenStore(DPAPI, current user)";
}
